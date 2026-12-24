// Copyright (c) 2025 WSO2 LLC (http://www.wso2.com).
//
// WSO2 LLC. licenses this file to you under the Apache License,
// Version 2.0 (the "License"); you may not use this file except
// in compliance with the License.
// You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing,
// software distributed under the License is distributed on an
// "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
// KIND, either express or implied.  See the License for the
// specific language governing permissions and limitations
// under the License.

import ballerina/file;
import ballerina/io;
import ballerina/test;

// Helper function to validate document structure and metadata
isolated function validateDocument(Document document, string? expectedMimeType, string expectedFileName) returns error? {
    // Validate document type
    test:assertEquals(document.'type, "text", "Document type should be 'text'");

    // Validate metadata exists and has expected fields
    Metadata? metadata = document.metadata;
    if metadata is () {
        test:assertFail("Document metadata should not be null");
    }

    // Validate mime type
    test:assertEquals(metadata.mimeType, expectedMimeType, string `MIME type should be '${expectedMimeType.toString()}'`);

    // Validate file name
    test:assertEquals(metadata.fileName, expectedFileName, "File name doesn't match expected value");

    // Validate content is not empty
    anydata content = document.content;
    if content is string {
        test:assertTrue(content.length() > 0, "Document content should not be empty");
    } else {
        test:assertFail("Document content should be a string");
    }
}

// Helper function to get single document from result
isolated function getSingleDocument(Document[]|Document|Error result) returns Document|error {
    if result is Error {
        return error("Document loading failed: " + result.message());
    }

    Document document;
    if result is Document[] {
        test:assertEquals(result.length(), 1, "Should return array with single document");
        document = result[0];
    } else {
        document = result;
    }
    return document;
}

@test:Config {groups: ["pdf", "document-loader"]}
function testTextDataLoaderLoadPdf() returns error? {
    // Test PDF loading with a sample PDF file
    string pdfPath = "tests/resources/data-loader/TestDoc.pdf";
    TextDataLoader loader = check new (pdfPath);

    Document[]|Document|Error result = loader.load();
    Document document = check getSingleDocument(result);
    check validateDocument(document, "application/pdf", "TestDoc.pdf");
}

@test:Config {groups: ["document-loader", "error-handling"]}
function testTextDataLoaderUnsupportedFileType() returns error? {
    // Test with an unsupported file type
    string unsupportedPath = "tests/resources/data-loader/test.txt";
    TextDataLoader loader = check new (unsupportedPath);

    Document[]|Document|Error result = loader.load();

    // Verify the result is an error for unsupported file types
    if result is Error {
        test:assertTrue(result.message().includes("Unsupported file type: txt"),
                "Should return error for unsupported file types with file extension");
    } else {
        test:assertFail("Should return error for unsupported file types");
    }
}

@test:Config {groups: ["docx", "document-loader"]}
function testTextDataLoaderLoadDocx() returns error? {
    // Test DOCX loading with a sample DOCX file
    string docxPath = "tests/resources/data-loader/TestDoc.docx";
    TextDataLoader loader = check new (docxPath);

    Document[]|Document|Error result = loader.load();
    Document document = check getSingleDocument(result);
    check validateDocument(document, "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "TestDoc.docx");
}

@test:Config {groups: ["pptx", "document-loader"]}
function testTextDataLoaderLoadPptx() returns error? {
    // Test PPTX loading with a sample PPTX file
    string pptxPath = "tests/resources/data-loader/Test presentation.pptx";
    TextDataLoader loader = check new (pptxPath);

    Document[]|Document|Error result = loader.load();
    Document document = check getSingleDocument(result);
    check validateDocument(document, "application/vnd.openxmlformats-officedocument.presentationml.presentation", "Test presentation.pptx");
}

@test:Config {groups: ["md", "document-loader"]}
function testTextDataLoaderLoadMarkdown() returns error? {
    string mdPath = "tests/resources/data-loader/Test.md";
    TextDataLoader loader = check new (mdPath);

    Document[]|Document|Error result = loader.load();
    Document document = check getSingleDocument(result);
    check validateDocument(document, (), "Test.md");
}

@test:Config {groups: ["html", "document-loader"]}
function testTextDataLoaderHtml() returns error? {
    string htmlPath = "tests/resources/data-loader/Test.html";
    TextDataLoader loader = check new (htmlPath);

    Document[]|Document|Error result = loader.load();
    Document document = check getSingleDocument(result);
    check validateDocument(document, (), "Test.html");
}

@test:Config {groups: ["html", "document-loader"]}
function testTextDataLoaderHtm() returns error? {
    string htmlPath = "tests/resources/data-loader/Test.htm";
    TextDataLoader loader = check new (htmlPath);

    Document[]|Document|Error result = loader.load();
    Document document = check getSingleDocument(result);
    check validateDocument(document, (), "Test.htm");
}

@test:Config {groups: ["document-loader", "error-handling", "pdf"]}
function testTextDataLoaderFileDoesNotExist() returns error? {
    // Test with a non-existent file path
    string nonExistentPath = "tests/resources/data-loader/non_existent_file.pdf";

    // Test constructor with non-existent file
    TextDataLoader|Error loader = new (nonExistentPath);

    // Verify the constructor returns an error for non-existent files
    if loader is Error {
        test:assertTrue(loader.message().includes("File does not exist"),
                "Error message should indicate file does not exist");
    } else {
        test:assertFail("Constructor should return error for non-existent files");
    }
}

@test:Config {groups: ["document-loader", "error-handling", "pdf"]}
function testTextDataLoaderCaseInsensitiveExtensions() returns error? {
    // Test that uppercase extensions work (assuming we can create test files with uppercase extensions)
    // This test validates the case-insensitive extension checking
    string pdfPath = "tests/resources/data-loader/TestDoc.pdf";
    TextDataLoader loader = check new (pdfPath);

    // This should work even though we check with .PDF, .Pdf etc. internally
    Document[]|Document|Error result = loader.load();
    Document document = check getSingleDocument(result);
    check validateDocument(document, "application/pdf", "TestDoc.pdf");
}

@test:Config {groups: ["document-loader"]}
function testTextDataLoaderLoadsUppercaseExtension() returns error? {
    string mdPath = check file:createTemp(suffix = ".MD");
    check io:fileWriteString(mdPath, check io:fileReadString("tests/resources/data-loader/Test.md"));
    TextDataLoader loader = check new (mdPath);

    Document document = check getSingleDocument(loader.load());
    test:assertEquals(document.metadata?.fileName, check file:basename(mdPath));
    check file:remove(mdPath);
}

@test:Config {groups: ["document-loader"]}
function testGetFileTypeIgnoresCaseAndDirectoryDots() {
    test:assertEquals(getFileType("docs/REPORT.PDF"), PDF);
    test:assertEquals(getFileType("notes.Md"), MARKDOWN);
    test:assertEquals(getFileType("page.HTM"), HTM);
    test:assertEquals(getFileExtension("./docs/README"), "unknown",
            "A dot in a directory name must not be taken as the file extension");
    test:assertEquals(getFileExtension("v1.2/notes"), "unknown");
    // Windows paths use backslashes as separators.
    test:assertEquals(getFileType("C:\\docs.v1\\REPORT.PDF"), PDF);
    test:assertEquals(getFileExtension("C:\\v1.2\\notes"), "unknown");
}

@test:Config {groups: ["document-loader", "error-handling"]}
function testTextDataLoaderImprovedErrorMessage() returns error? {
    // Test that error message includes file extension
    string unsupportedPath = "tests/resources/data-loader/test.txt";
    TextDataLoader loader = check new (unsupportedPath);

    Document[]|Document|Error result = loader.load();

    if result is Error {
        // Verify error message includes the file extension
        test:assertTrue(result.message().includes("Unsupported file type: txt"),
                "Error message should include the file extension");
    } else {
        test:assertFail("Should return error for unsupported file types");
    }
}

@test:Config {groups: ["document-loader", "multiple-files", "pdf", "docx", "pptx"]}
function testTextDataLoaderMultipleFiles() returns error? {
    // Test loading multiple files at once
    string pdfPath = "tests/resources/data-loader/TestDoc.pdf";
    string docxPath = "tests/resources/data-loader/TestDoc.docx";
    string pptxPath = "tests/resources/data-loader/Test presentation.pptx";

    TextDataLoader loader = check new (pdfPath, docxPath, pptxPath);

    Document[]|Document|Error result = loader.load();

    // Since we're loading multiple files, the result should be an array
    if result is Document[] {
        test:assertEquals(result.length(), 3, "Should return array with 3 documents");

        // Validate each document
        Document pdfDoc = result[0];
        Document docxDoc = result[1];
        Document pptxDoc = result[2];

        check validateDocument(pdfDoc, "application/pdf", "TestDoc.pdf");
        check validateDocument(docxDoc, "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "TestDoc.docx");
        check validateDocument(pptxDoc, "application/vnd.openxmlformats-officedocument.presentationml.presentation", "Test presentation.pptx");
    } else {
        test:assertFail("Should return array of documents when loading multiple files");
    }
}

@test:Config {groups: ["document-loader", "multiple-files", "single-file", "pdf"]}
function testTextDataLoaderSingleFileReturnsSingleDocument() returns error? {
    // Test that loading a single file returns a single document (not an array)
    string pdfPath = "tests/resources/data-loader/TestDoc.pdf";

    TextDataLoader loader = check new (pdfPath);

    Document[]|Document|Error result = loader.load();

    // When loading a single file, the result should be a single document
    if result is Document {
        check validateDocument(result, "application/pdf", "TestDoc.pdf");
    } else {
        test:assertFail("Should return single document when loading single file");
    }
}

@test:Config {groups: ["document-loader", "multiple-files", "error-handling", "pdf"]}
function testTextDataLoaderMultipleFilesWithInvalidFile() returns error? {
    // Test loading multiple files where one doesn't exist
    string pdfPath = "tests/resources/data-loader/TestDoc.pdf";
    string nonExistentPath = "tests/resources/data-loader/non_existent_file.docx";

    // Constructor should fail if any file doesn't exist
    TextDataLoader|Error loader = new (pdfPath, nonExistentPath);

    if loader is Error {
        return test:assertTrue(loader.message().includes("File does not exist"),
                "Error message should indicate file does not exist");
    }
    test:assertFail("Constructor should return error when any file doesn't exist");
}

@test:Config {groups: ["docx", "document-loader", "error-handling"]}
function testTextDataLoaderRejectsDocxZipBomb() returns error? {
    // A 6 KB DOCX whose text expands to 5,000,000 characters.
    TextDataLoader loader = check new ("tests/resources/data-loader/ZipBomb.docx");

    Document[]|Document|Error result = loader.load();
    if result !is Error {
        test:assertFail("A DOCX that expands more than 100x should be rejected");
    }
    test:assertTrue(result.message().includes("Zip bomb"), result.message());
}

@test:Config {groups: ["document-loader", "error-handling", "pdf", "docx", "pptx", "md"]}
function testTextDataLoaderRejectsTextLongerThanLimit() {
    (TextDocument|Error)[] results = [
        readPdfNative("tests/resources/data-loader/TestDoc.pdf", 5),
        readDocxNative("tests/resources/data-loader/TestDoc.docx", 5, MB, MB),
        readPptxNative("tests/resources/data-loader/Test presentation.pptx", 5, MB, MB),
        readMarkupDocument("tests/resources/data-loader/Test.md", 5)
    ];
    foreach TextDocument|Error result in results {
        if result !is Error {
            test:assertFail("Text longer than the limit should be rejected");
        }
        test:assertTrue(result.message().includes("exceeds the maximum of 5 characters"), result.message());
    }
}

@test:Config {groups: ["document-loader", "error-handling"]}
function testTextDataLoaderRejectsFileLargerThanLimit() {
    string pdfPath = "tests/resources/data-loader/TestDoc.pdf";
    Error? result = checkFileSize(pdfPath, 10);
    if result !is Error {
        test:assertFail("A file larger than the limit should be rejected");
    }
    test:assertTrue(result.message().includes("exceeds the maximum of 10 bytes"), result.message());
    test:assertEquals(checkFileSize(pdfPath, textDataLoaderLimits.maxFileSize), ());
}

const MB = 1024 * 1024;

@test:Config {groups: ["document-loader", "error-handling", "docx", "pptx"]}
function testTextDataLoaderRejectsOoxmlEntryLargerThanLimit() {
    (TextDocument|Error)[] results = [
        readDocxNative("tests/resources/data-loader/TestDoc.docx", MB, 100, MB),
        readPptxNative("tests/resources/data-loader/Test presentation.pptx", MB, 100, MB)
    ];
    foreach TextDocument|Error result in results {
        if result !is Error {
            test:assertFail("An entry that expands past the limit should be rejected");
        }
        test:assertTrue(result.message().includes("expands to more than 100 bytes, the maximum set by " +
                "'textDataLoaderLimits.maxEntrySize'"), result.message());
    }
}

@test:Config {groups: ["document-loader", "error-handling", "docx"]}
function testTextDataLoaderRejectsOoxmlExpandingPastLimit() {
    TextDocument|Error result = readDocxNative("tests/resources/data-loader/TestDoc.docx", MB, MB, 1000);
    if result !is Error {
        test:assertFail("A document whose entries together expand past the limit should be rejected");
    }
    test:assertTrue(result.message().includes("expands to more than 1000 bytes, the maximum set by " +
            "'textDataLoaderLimits.maxExpandedSize'"), result.message());
}
