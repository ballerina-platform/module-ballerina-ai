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
import org.apache.poi.openxml4j.util.ZipSecureFile;
import org.apache.tika.exception.TikaException;
import org.apache.tika.exception.WriteLimitReachedException;
import org.apache.tika.metadata.Metadata;
import org.apache.tika.parser.ParseContext;
import org.apache.tika.parser.Parser;
import org.apache.tika.parser.microsoft.ooxml.OOXMLParser;
import org.apache.tika.parser.pdf.PDFParser;
import org.apache.tika.sax.BodyContentHandler;
import org.xml.sax.SAXException;

import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Path;
import java.nio.file.Paths;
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

    // POI's default: a zip entry whose compressed size is under 1% of its expanded size is treated as a zip bomb.
    private static final double POI_DEFAULT_MIN_INFLATE_RATIO = 0.01d;

    // MIME type constants
    private static final String MIME_TYPE_PDF = "application/pdf";
    private static final String MIME_TYPE_DOCX =
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
    private static final String MIME_TYPE_PPTX =
            "application/vnd.openxmlformats-officedocument.presentationml.presentation";

    // Tika parsers are thread-safe, so one instance of each is shared.
    private static final Parser PDF_PARSER = new PDFParser();
    private static final Parser OOXML_PARSER = new OOXMLParser();

    static {
        // Loading OOXMLParser turns off POI's zip-bomb check for the whole JVM, because Tika expects
        // AutoDetectParser's SecureContentHandler to guard against zip bombs instead. This loader calls OOXMLParser
        // directly, without that guard, so turn POI's check back on now that OOXMLParser has loaded.
        if (ZipSecureFile.getMinInflateRatio() < 0) {
            ZipSecureFile.setMinInflateRatio(POI_DEFAULT_MIN_INFLATE_RATIO);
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
        return readDocument(filePath.getValue(), maxContentLength, PDF_PARSER, MIME_TYPE_PDF);
    }

    public static Object readDocx(BString filePath, long maxContentLength) {
        return readDocument(filePath.getValue(), maxContentLength, OOXML_PARSER, MIME_TYPE_DOCX);
    }

    public static Object readPptx(BString filePath, long maxContentLength) {
        return readDocument(filePath.getValue(), maxContentLength, OOXML_PARSER, MIME_TYPE_PPTX);
    }

    private static Object readDocument(String path, long maxContentLength, Parser parser, String mimeType) {
        try {
            return parse(path, maxContentLength, parser, mimeType).toBallerinaTextDocument();
        } catch (IOException | TikaException | SAXException e) {
            if (WriteLimitReachedException.isWriteLimitReached(e)) {
                return createError(String.format(
                        "Text in document '%s' exceeds the maximum of %d characters set by " +
                                "'textDataLoaderMaxContentLength'", getFileName(path), maxContentLength));
            }
            return createError("Error reading document: " + e.getMessage());
        } catch (RuntimeException e) {
            return createError("Unexpected error: " + e.getMessage());
        } catch (OutOfMemoryError e) {
            // The memory was taken by this parse and is unreachable once it fails, so fail this document
            // instead of letting the error end the whole process.
            return createError("Not enough memory to read document '" + getFileName(path) + "'");
        }
    }

    static TextDocumentInfo parse(String path, long maxContentLength, Parser parser, String mimeType)
            throws IOException, TikaException, SAXException {
        try (InputStream inputStream = new FileInputStream(path)) {
            // The handler throws WriteLimitReachedException once the extracted text passes the limit.
            BodyContentHandler handler = new BodyContentHandler((int) Math.min(maxContentLength, Integer.MAX_VALUE));
            Metadata metadata = new Metadata();
            parser.parse(inputStream, handler, metadata, new ParseContext());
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
