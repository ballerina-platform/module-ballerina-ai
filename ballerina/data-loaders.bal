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
import ballerina/jballerina.java;

# Limits that bound the memory `TextDataLoader` uses to load one file. A file that passes a limit is rejected with
# an `ai:Error`, so that a small document cannot expand until it exhausts the memory of the process.
#
# + maxFileSize - The largest file, in bytes, that is loaded
# + maxContentLength - The most characters of text extracted from a file
# + maxEntrySize - The most bytes one entry of a DOCX or PPTX file may expand to. POI holds an expanded entry in
# memory, needing several times its size, before any text is extracted
# + maxExpandedSize - The most bytes all entries of a DOCX or PPTX file together may expand to
public type TextDataLoaderLimits record {|
    int maxFileSize = 100 * 1024 * 1024;
    int maxContentLength = 10000000;
    int maxEntrySize = 50 * 1024 * 1024;
    int maxExpandedSize = 100 * 1024 * 1024;
|};

# The limits `TextDataLoader` applies to every file it loads.
configurable TextDataLoaderLimits textDataLoaderLimits = {};

# Represents a data loader that can load documents from various sources.
public type DataLoader isolated object {
    # Loads documents from a source.
    # + return - document or an array of documents, or an `ai:Error` if the loading fails
    public isolated function load() returns Document[]|Document|Error;
};

# Dataloader that can be used to load supported file types as `TextDocument`s.
# Currently only supports `pdf`, `docx`, `markdown`, `html`, and `pptx` file types.
public isolated class TextDataLoader {
    *DataLoader;
    final readonly & string[] paths;

    # Initializes the data loader with the given paths.
    # + paths - The paths to the files to load
    # + return - an error if the file does not exist
    public isolated function init(string... paths) returns Error? {
        // Check if the file exists by trying to get metadata
        foreach string path in paths {
            file:MetaData|error metadata = file:getMetaData(path);
            if metadata is error {
                return error Error("File does not exist: " + path);
            }
        }
        self.paths = paths.cloneReadOnly();
    }

    # Loads documents as `TextDocument`s from a source.
    # + return - document or an array of documents, or an `ai:Error` if the loading fails
    public isolated function load() returns Document[]|Document|Error {
        Document[] documents = from string path in self.paths
            select check loadDocument(path);
        if documents.length() == 1 {
            return documents[0];
        }
        return documents;
    }
}

isolated function loadDocument(string path) returns Document|Error {
    string? fileType = getFileType(path);
    if fileType is () {
        string extension = getFileExtension(path);
        return error Error(string `Unsupported file type: ${extension}`);
    }
    TextDataLoaderLimits {maxFileSize, maxContentLength, maxEntrySize, maxExpandedSize} = textDataLoaderLimits;
    check checkFileSize(path, maxFileSize);

    match fileType {
        HTML|HTM|MARKDOWN => {
            return readMarkupDocument(path, maxContentLength);
        }
        PDF => {
            return readPdfNative(path, maxContentLength);
        }
        DOCX => {
            return readDocxNative(path, maxContentLength, maxEntrySize, maxExpandedSize);
        }
        PPTX => {
            return readPptxNative(path, maxContentLength, maxEntrySize, maxExpandedSize);
        }
    }
    return error Error("Unexpected error in file type processing");
}

enum SupportedFileType {
    PDF = "pdf",
    DOCX = "docx",
    PPTX = "pptx",
    HTML = "html",
    HTM = "htm",
    MARKDOWN = "md"
}

isolated function getFileType(string path) returns SupportedFileType? {
    match getFileExtension(path) {
        "html" => {return HTML;}
        "htm" => {return HTM;}
        "md" => {return MARKDOWN;}
        "pdf" => {return PDF;}
        "docx" => {return DOCX;}
        "pptx" => {return PPTX;}
        _ => {return ();}
    }
}

isolated function getFileExtension(string path) returns string {
    // Only the file name can carry the extension; a dot in a directory name does not.
    int lastSeparatorIndex = int:max(path.lastIndexOf("/") ?: -1, path.lastIndexOf("\\") ?: -1);
    string fileName = path.substring(lastSeparatorIndex + 1);
    int? lastDotIndex = fileName.lastIndexOf(".");
    if lastDotIndex is () {
        return "unknown";
    }
    return fileName.substring(lastDotIndex + 1).toLowerAscii();
}

isolated function readMarkupDocument(string filePath, int maxContentLength) returns TextDocument|Error {
    do {
        string fileName = check file:basename(filePath);
        file:MetaData meta = check file:getMetaData(filePath);
        string content = check io:fileReadString(filePath);
        if content.length() > maxContentLength {
            return error Error(string `Text in document '${fileName}' exceeds the maximum of ${
                maxContentLength} characters set by 'textDataLoaderLimits.maxContentLength'`);
        }
        Metadata metadata = {fileName, modifiedAt: meta.modifiedTime, fileSize: <decimal>meta.size};
        return {content, metadata};
    } on fail error e {
        return error(string `failed to create document from file '${filePath}': ${e.message()}`, e);
    }
}

isolated function checkFileSize(string path, int maxFileSize) returns Error? {
    file:MetaData|error meta = file:getMetaData(path);
    if meta is error {
        return error Error(string `Failed to read the size of file '${path}': ${meta.message()}`, meta);
    }
    if meta.size > maxFileSize {
        return error Error(string `File '${path}' is ${meta.size} bytes, which exceeds the maximum of ${
            maxFileSize} bytes set by 'textDataLoaderLimits.maxFileSize'`);
    }
}

isolated function readPdfNative(string path, int maxContentLength) returns TextDocument|Error = @java:Method {
    'class: "io.ballerina.stdlib.ai.TextDataLoader",
    name: "readPdf"
} external;

isolated function readDocxNative(string path, int maxContentLength, int maxEntrySize, int maxExpandedSize)
        returns TextDocument|Error = @java:Method {
    'class: "io.ballerina.stdlib.ai.TextDataLoader",
    name: "readDocx"
} external;

isolated function readPptxNative(string path, int maxContentLength, int maxEntrySize, int maxExpandedSize)
        returns TextDocument|Error = @java:Method {
    'class: "io.ballerina.stdlib.ai.TextDataLoader",
    name: "readPptx"
} external;
