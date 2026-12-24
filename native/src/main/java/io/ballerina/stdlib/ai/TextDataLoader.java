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

import io.ballerina.runtime.api.creators.TypeCreator;
import io.ballerina.runtime.api.creators.ValueCreator;
import io.ballerina.runtime.api.types.RecordType;
import io.ballerina.runtime.api.utils.StringUtils;
import io.ballerina.runtime.api.values.BMap;
import io.ballerina.runtime.api.values.BString;
import org.apache.commons.compress.archivers.zip.ZipArchiveEntry;
import org.apache.poi.openxml4j.util.ZipSecureFile;
import org.apache.tika.exception.TikaException;
import org.apache.tika.exception.WriteLimitReachedException;
import org.apache.tika.io.TikaInputStream;
import org.apache.tika.metadata.Metadata;
import org.apache.tika.parser.ParseContext;
import org.apache.tika.parser.Parser;
import org.apache.tika.parser.microsoft.ooxml.OOXMLParser;
import org.apache.tika.parser.pdf.PDFParser;
import org.apache.tika.parser.pdf.PDFParserConfig;
import org.apache.tika.sax.BodyContentHandler;
import org.xml.sax.SAXException;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;

import static io.ballerina.stdlib.ai.ModuleUtils.createError;

public class TextDataLoader {

    private static final String TYPE_FIELD = "type";
    private static final String METADATA_FIELD = "metadata";
    private static final String CONTENT_FIELD = "content";
    private static final String MIME_TYPE_FIELD = "mimeType";
    private static final String FILE_NAME_FIELD = "fileName";
    private static final String DEFAULT_MIME_TYPE = "application/octet-stream";
    private static final String TEXT_DOCUMENT_TYPE = "text";
    private static final String TEXT_DOCUMENT_RECORD = "TextDocument";
    private static final String X_TIKA_PREFIX = "x-tika";

    // POI's defaults for the zip settings that loading Tika's OOXMLParser changes for the whole JVM, and the values
    // Tika 3.2.2 sets them to.
    private static final double POI_DEFAULT_MIN_INFLATE_RATIO = 0.01d;
    private static final long POI_DEFAULT_MAX_FILE_COUNT = 1_000;
    private static final double TIKA_MIN_INFLATE_RATIO = -1.0d;
    private static final long TIKA_MAX_FILE_COUNT = 10_000;

    // The most entries a DOCX or PPTX may have: POI's default, applied here whatever the JVM-wide setting is.
    private static final int MAX_OOXML_ENTRIES = 1_000;

    // PDFBox keeps up to this many bytes of a PDF's streams in the heap and spills the rest to temporary files.
    private static final long PDF_MAX_MAIN_MEMORY_BYTES = 64L * 1024 * 1024;

    // MIME type constants
    private static final String MIME_TYPE_PDF = "application/pdf";
    private static final String MIME_TYPE_DOCX =
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
    private static final String MIME_TYPE_PPTX =
            "application/vnd.openxmlformats-officedocument.presentationml.presentation";

    // Tika parsers are thread-safe, so one instance of each is shared.
    private static final Parser PDF_PARSER = new PDFParser();
    private static final Parser OOXML_PARSER;

    static {
        // When its class loads, OOXMLParser turns off POI's zip-bomb ratio check and raises POI's entry-count limit
        // for every user of POI in the JVM, because Tika expects AutoDetectParser to guard against zip bombs instead.
        // Put back the values in force before it loaded. If Tika had already loaded and changed them, put back POI's
        // defaults. This loader does not rely on these settings: checkOoxmlExpansion applies its own limits.
        double minInflateRatio = ZipSecureFile.getMinInflateRatio();
        long maxFileCount = ZipSecureFile.getMaxFileCount();
        OOXML_PARSER = new OOXMLParser();
        boolean setByTika = minInflateRatio == TIKA_MIN_INFLATE_RATIO && maxFileCount == TIKA_MAX_FILE_COUNT;
        ZipSecureFile.setMinInflateRatio(setByTika ? POI_DEFAULT_MIN_INFLATE_RATIO : minInflateRatio);
        ZipSecureFile.setMaxFileCount(setByTika ? POI_DEFAULT_MAX_FILE_COUNT : maxFileCount);
    }

    /**
     * A document passed one of the loader's limits. Its message is returned to the caller as is.
     */
    static class DocumentLimitException extends IOException {
        DocumentLimitException(String message) {
            super(message);
        }
    }

    record TextDocumentInfo(
            String mimeType,
            String fileName,
            Map<String, String> metadata,
            String content
    ) {

        BMap<BString, Object> toBallerinaTextDocument() {
            RecordType resultRecordType =
                    TypeCreator.createRecordType(TEXT_DOCUMENT_RECORD, ModuleUtils.getModule(), 0, false, 0);
            BMap<BString, Object> textDocument = ValueCreator.createRecordValue(resultRecordType);

            // Set the type field to "text"
            textDocument.put(StringUtils.fromString(TYPE_FIELD), StringUtils.fromString(TEXT_DOCUMENT_TYPE));

            // Set the content field
            textDocument.put(StringUtils.fromString(CONTENT_FIELD), StringUtils.fromString(content()));

            // Create metadata map with mimeType, fileName and other metadata
            BMap<BString, Object> metadataMap = ValueCreator.createMapValue();
            metadataMap.put(StringUtils.fromString(MIME_TYPE_FIELD),
                    StringUtils.fromString(mimeType() != null ? mimeType() : DEFAULT_MIME_TYPE));
            metadataMap.put(StringUtils.fromString(FILE_NAME_FIELD), StringUtils.fromString(fileName()));

            // Add all other metadata
            for (Map.Entry<String, String> entry : metadata().entrySet()) {
                metadataMap.put(StringUtils.fromString(entry.getKey()), StringUtils.fromString(entry.getValue()));
            }

            textDocument.put(StringUtils.fromString(METADATA_FIELD), metadataMap);

            return textDocument;
        }
    }

    public static Object readPdf(BString filePath, long maxContentLength) {
        String path = filePath.getValue();
        return toBallerina(path, maxContentLength, () -> parsePdf(path, maxContentLength));
    }

    public static Object readDocx(BString filePath, long maxContentLength, long maxEntrySize, long maxExpandedSize) {
        String path = filePath.getValue();
        return toBallerina(path, maxContentLength,
                () -> parseOoxml(path, MIME_TYPE_DOCX, maxContentLength, maxEntrySize, maxExpandedSize));
    }

    public static Object readPptx(BString filePath, long maxContentLength, long maxEntrySize, long maxExpandedSize) {
        String path = filePath.getValue();
        return toBallerina(path, maxContentLength,
                () -> parseOoxml(path, MIME_TYPE_PPTX, maxContentLength, maxEntrySize, maxExpandedSize));
    }

    @FunctionalInterface
    interface DocumentParse {
        TextDocumentInfo run() throws IOException, TikaException, SAXException;
    }

    private static Object toBallerina(String path, long maxContentLength, DocumentParse parse) {
        try {
            return parse.run().toBallerinaTextDocument();
        } catch (DocumentLimitException e) {
            return createError(e.getMessage());
        } catch (IOException | TikaException | SAXException e) {
            if (WriteLimitReachedException.isWriteLimitReached(e)) {
                return createError(String.format("Text in document '%s' exceeds the maximum of %d characters set " +
                        "by 'textDataLoaderLimits.maxContentLength'", getFileName(path), maxContentLength));
            }
            return createError("Error reading document: " + e.getMessage());
        } catch (RuntimeException e) {
            return createError("Unexpected error: " + e.getMessage());
        } catch (OutOfMemoryError e) {
            // Best effort only: the limits are what bound memory. The parse's memory is unreachable once it fails,
            // so creating this error usually succeeds, but it needs heap too and may fail again.
            return createError("Not enough memory to read document '" + getFileName(path) + "'");
        }
    }

    /**
     * Parses a PDF. Its memory is bounded before text extraction as follows: the file is at most
     * {@code textDataLoaderLimits.maxFileSize} bytes and is read from disk rather than copied into the heap, PDFBox
     * keeps at most {@link #PDF_MAX_MAIN_MEMORY_BYTES} of decoded streams in the heap and spills the rest to
     * temporary files, and the extracted text is limited to {@code maxContentLength} characters.
     */
    static TextDocumentInfo parsePdf(String path, long maxContentLength)
            throws IOException, TikaException, SAXException {
        PDFParserConfig config = new PDFParserConfig();
        config.setMaxMainMemoryBytes(PDF_MAX_MAIN_MEMORY_BYTES);
        ParseContext context = new ParseContext();
        context.set(PDFParserConfig.class, config);
        return parse(path, MIME_TYPE_PDF, maxContentLength, PDF_PARSER, context);
    }

    /**
     * Parses a DOCX or PPTX. POI holds a part's expanded XML in memory before Tika emits any text, so the package is
     * checked against the expansion limits first, without holding any part in memory.
     */
    static TextDocumentInfo parseOoxml(String path, String mimeType, long maxContentLength, long maxEntrySize,
                                       long maxExpandedSize) throws IOException, TikaException, SAXException {
        checkOoxmlExpansion(path, maxEntrySize, maxExpandedSize);
        return parse(path, mimeType, maxContentLength, OOXML_PARSER, new ParseContext());
    }

    /**
     * Expands every entry of a zip package without keeping it, and fails once the package has more than
     * {@link #MAX_OOXML_ENTRIES} entries, an entry expands to more than {@code maxEntrySize} bytes, or all entries
     * together expand to more than {@code maxExpandedSize} bytes. It counts the bytes actually expanded, not the
     * sizes the zip declares, and reads the zip with POI's own zip reader, so it sees the entries POI parses.
     */
    static void checkOoxmlExpansion(String path, long maxEntrySize, long maxExpandedSize) throws IOException {
        String fileName = getFileName(path);
        byte[] buffer = new byte[8192];
        long expandedSize = 0;
        int entryCount = 0;
        try (ZipSecureFile zip = new ZipSecureFile(path)) {
            Enumeration<ZipArchiveEntry> entries = zip.getEntries();
            while (entries.hasMoreElements()) {
                ZipArchiveEntry entry = entries.nextElement();
                if (++entryCount > MAX_OOXML_ENTRIES) {
                    throw new DocumentLimitException(String.format(
                            "Document '%s' has more than %d entries", fileName, MAX_OOXML_ENTRIES));
                }
                long entrySize = 0;
                try (InputStream in = zip.getInputStream(entry)) {
                    int read;
                    while ((read = in.read(buffer)) != -1) {
                        entrySize += read;
                        expandedSize += read;
                        if (entrySize > maxEntrySize) {
                            throw new DocumentLimitException(String.format("Entry '%s' of document '%s' expands to " +
                                    "more than %d bytes, the maximum set by 'textDataLoaderLimits.maxEntrySize'",
                                    entry.getName(), fileName, maxEntrySize));
                        }
                        if (expandedSize > maxExpandedSize) {
                            throw new DocumentLimitException(String.format("Document '%s' expands to more than %d " +
                                    "bytes, the maximum set by 'textDataLoaderLimits.maxExpandedSize'",
                                    fileName, maxExpandedSize));
                        }
                    }
                }
            }
        }
    }

    private static TextDocumentInfo parse(String path, String mimeType, long maxContentLength, Parser parser,
                                          ParseContext context) throws IOException, TikaException, SAXException {
        // Opening the file by path lets PDFBox and POI read it from disk instead of buffering the stream in memory.
        try (TikaInputStream inputStream = TikaInputStream.get(Paths.get(path))) {
            // The handler throws WriteLimitReachedException once the extracted text passes the limit.
            BodyContentHandler handler = new BodyContentHandler((int) Math.min(maxContentLength, Integer.MAX_VALUE));
            Metadata metadata = new Metadata();
            parser.parse(inputStream, handler, metadata, context);
            return new TextDocumentInfo(mimeType, getFileName(path), extractMetadata(metadata), handler.toString());
        }
    }

    private static String getFileName(String filePath) {
        if (filePath == null || filePath.isBlank()) {
            return null;
        }

        Path path = Paths.get(filePath);
        Path fileNamePath = path.getFileName();
        if (fileNamePath != null) {
            return fileNamePath.toString();
        }
        return null;
    }

    static Map<String, String> extractMetadata(Metadata metadata) {
        Map<String, String> metadataMap = new HashMap<>();
        for (String name : metadata.names()) {
            if (name != null && name.toLowerCase(Locale.ENGLISH).startsWith(X_TIKA_PREFIX)) {
                continue;
            }
            String[] values = metadata.getValues(name);
            if (values != null && values.length > 0) {
                String value = values.length == 1 ? values[0] : String.join("; ", values);
                metadataMap.put(name, value);
            }
        }
        return metadataMap;
    }
}
