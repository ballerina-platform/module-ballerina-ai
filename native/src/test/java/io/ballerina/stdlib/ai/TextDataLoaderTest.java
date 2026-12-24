/*
 *  Copyright (c) 2025, WSO2 LLC. (http://www.wso2.com).
 *
 *  WSO2 LLC. licenses this file to you under the Apache License,
 *  Version 2.0 (the "License"); you may not use this file except
 *  in compliance with the License.
 *  You may obtain a copy of the License at
 *
 *    http://www.apache.org/licenses/LICENSE-2.0
 *
 *  Unless required by applicable law or agreed to in writing,
 *  software distributed under the License is distributed on an
 *  "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
 *  KIND, either express or implied.  See the License for the
 *  specific language governing permissions and limitations
 *  under the License.
 */

package io.ballerina.stdlib.ai;

import org.apache.poi.openxml4j.util.ZipSecureFile;
import org.apache.tika.exception.TikaException;
import org.apache.tika.exception.WriteLimitReachedException;
import org.apache.tika.parser.microsoft.ooxml.OOXMLParser;
import org.testng.Assert;
import org.testng.annotations.Test;
import org.xml.sax.SAXException;

import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.Random;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

public class TextDataLoaderTest {

    private static final String DOCX = "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
    private static final String PPTX = "application/vnd.openxmlformats-officedocument.presentationml.presentation";
    private static final long NO_LIMIT = Long.MAX_VALUE;
    private static final long MB = 1024 * 1024;

    private static String resource(String name) {
        return Paths.get(System.getProperty("user.dir"))
                .resolve("src/test/resources")
                .resolve("doc-reader-test")
                .resolve(name)
                .toString();
    }

    private static String parseDocx(String path, long maxContentLength)
            throws TikaException, IOException, SAXException {
        return TextDataLoader.parseOoxml(path, DOCX, maxContentLength, NO_LIMIT, NO_LIMIT).content();
    }

    @Test
    public void testParsePDF() throws TikaException, IOException, SAXException {
        String content = TextDataLoader.parsePdf(resource("TestDoc.pdf"), NO_LIMIT).content();

        Assert.assertNotNull(content, "PDF parsing result should not be null");
        Assert.assertFalse(content.trim().isEmpty(), "PDF parsing result should not be empty");
        Assert.assertTrue(content.length() > 100, "PDF should contain substantial content");
    }

    @Test
    public void testParseOfficeXDocx() throws TikaException, IOException, SAXException {
        String result = parseDocx(resource("TestDoc.docx"), NO_LIMIT);

        Assert.assertNotNull(result, "DOCX parsing result should not be null");
        Assert.assertFalse(result.trim().isEmpty(), "DOCX parsing result should not be empty");
        Assert.assertTrue(result.length() > 10, "DOCX should contain substantial content");
    }

    @Test
    public void testParseOfficeXPptx() throws TikaException, IOException, SAXException {
        String result = TextDataLoader.parseOoxml(resource("Test presentation.pptx"), PPTX, NO_LIMIT, NO_LIMIT,
                NO_LIMIT).content();

        Assert.assertNotNull(result, "PPTX parsing result should not be null");
        Assert.assertFalse(result.trim().isEmpty(), "PPTX parsing result should not be empty");
        Assert.assertTrue(result.length() > 10, "PPTX should contain substantial content");
    }

    @Test(expectedExceptions = IOException.class)
    public void testParseOfficeXWithInvalidPath() throws TikaException, IOException, SAXException {
        parseDocx("non-existent-file.docx", NO_LIMIT);
    }

    @Test
    public void testDocxZipBombIsRejected() throws IOException {
        // About 5 MB of text that compresses to a few KB: far past POI's 100x zip-bomb ratio.
        Path docx = createDocx("A".repeat(5_000_000));
        try {
            parseDocx(docx.toString(), NO_LIMIT);
            Assert.fail("A DOCX that expands more than 100x should be rejected as a zip bomb");
        } catch (TikaException | SAXException | IOException e) {
            Assert.assertTrue(causeChainMentions(e, "Zip bomb"), "Unexpected error: " + e);
        } finally {
            Files.delete(docx);
        }
    }

    @Test
    public void testDocxTextLongerThanLimitIsRejected() throws IOException {
        Path docx = createDocx(randomText(200_000));
        try {
            parseDocx(docx.toString(), 1_000);
            Assert.fail("Text longer than the limit should be rejected");
        } catch (TikaException | SAXException | IOException e) {
            Assert.assertTrue(WriteLimitReachedException.isWriteLimitReached(e), "Unexpected error: " + e);
        } finally {
            Files.delete(docx);
        }
    }

    @Test
    public void testDocxTextWithinLimitIsLoaded() throws TikaException, IOException, SAXException {
        String text = randomText(200_000);
        Path docx = createDocx(text);
        try {
            String content = parseDocx(docx.toString(), 1_000_000);
            Assert.assertEquals(content.trim(), text);
        } finally {
            Files.delete(docx);
        }
    }

    @Test
    public void testPdfTextLongerThanLimitIsRejected() {
        try {
            TextDataLoader.parsePdf(resource("TestDoc.pdf"), 10);
            Assert.fail("Text longer than the limit should be rejected");
        } catch (TikaException | SAXException | IOException e) {
            Assert.assertTrue(WriteLimitReachedException.isWriteLimitReached(e), "Unexpected error: " + e);
        }
    }

    @Test
    public void testExpansionLimitsDoNotDependOnPoiSettings() throws IOException {
        // Expands to 5 MB but compresses well under POI's ratio, so only the loader's own limits can reject it.
        Path docx = createDocx(randomText(5_000_000));
        double minInflateRatio = ZipSecureFile.getMinInflateRatio();
        ZipSecureFile.setMinInflateRatio(-1.0d);
        try {
            TextDataLoader.checkOoxmlExpansion(docx.toString(), MB, NO_LIMIT);
            Assert.fail("An entry larger than maxEntrySize should be rejected");
        } catch (TextDataLoader.DocumentLimitException e) {
            Assert.assertTrue(e.getMessage().contains("textDataLoaderLimits.maxEntrySize"), e.getMessage());
        } finally {
            ZipSecureFile.setMinInflateRatio(minInflateRatio);
        }
        try {
            TextDataLoader.checkOoxmlExpansion(docx.toString(), NO_LIMIT, 2 * MB);
            Assert.fail("A package larger than maxExpandedSize should be rejected");
        } catch (TextDataLoader.DocumentLimitException e) {
            Assert.assertTrue(e.getMessage().contains("textDataLoaderLimits.maxExpandedSize"), e.getMessage());
        } finally {
            Files.delete(docx);
        }
    }

    @Test
    public void testOoxmlWithTooManyEntriesIsRejected() throws IOException {
        Path docx = Files.createTempFile("text-data-loader-test", ".docx");
        try (OutputStream out = Files.newOutputStream(docx); ZipOutputStream zip = new ZipOutputStream(out)) {
            for (int i = 0; i <= 1_000; i++) {
                addEntry(zip, "entry" + i + ".xml", "<a/>");
            }
        }
        try {
            TextDataLoader.checkOoxmlExpansion(docx.toString(), NO_LIMIT, NO_LIMIT);
            Assert.fail("A package with more than 1,000 entries should be rejected");
        } catch (TextDataLoader.DocumentLimitException e) {
            Assert.assertTrue(e.getMessage().contains("more than 1000 entries"), e.getMessage());
        } finally {
            Files.delete(docx);
        }
    }

    @Test
    public void testLoadingTikaLeavesPoiZipSettingsUnchanged() {
        // Loading TextDataLoader loads Tika's OOXMLParser, which turns off POI's zip-bomb ratio and raises POI's
        // entry-count limit to 10,000 for the whole JVM. TextDataLoader must put both back.
        new OOXMLParser();
        TextDataLoader.extractMetadata(new org.apache.tika.metadata.Metadata());
        Assert.assertEquals(ZipSecureFile.getMinInflateRatio(), 0.01d);
        Assert.assertEquals(ZipSecureFile.getMaxFileCount(), 1_000L);
    }

    private static boolean causeChainMentions(Throwable e, String text) {
        for (Throwable t = e; t != null; t = t.getCause()) {
            if (t.getMessage() != null && t.getMessage().contains(text)) {
                return true;
            }
        }
        return false;
    }

    private static String randomText(int length) {
        Random random = new Random(42);
        StringBuilder text = new StringBuilder(length);
        for (int i = 0; i < length; i++) {
            text.append(i % 8 == 7 ? ' ' : (char) ('a' + random.nextInt(26)));
        }
        return text.toString().trim();
    }

    private static Path createDocx(String text) throws IOException {
        Path docx = Files.createTempFile("text-data-loader-test", ".docx");
        try (OutputStream out = Files.newOutputStream(docx); ZipOutputStream zip = new ZipOutputStream(out)) {
            addEntry(zip, "[Content_Types].xml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
                    + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
                    + "<Default Extension=\"rels\" "
                    + "ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
                    + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
                    + "<Override PartName=\"/word/document.xml\" ContentType=\"application/"
                    + "vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>");
            addEntry(zip, "_rels/.rels", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
                    + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                    + "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/"
                    + "relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>");
            addEntry(zip, "word/document.xml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
                    + "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">"
                    + "<w:body><w:p><w:r><w:t>" + text + "</w:t></w:r></w:p></w:body></w:document>");
        }
        return docx;
    }

    private static void addEntry(ZipOutputStream zip, String name, String content) throws IOException {
        zip.putNextEntry(new ZipEntry(name));
        zip.write(content.getBytes(StandardCharsets.UTF_8));
        zip.closeEntry();
    }
}
