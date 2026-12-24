// Copyright (c) 2026 WSO2 LLC (http://www.wso2.com).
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

import ballerina/ai;
import ballerina/file;
import ballerina/io;
import ballerina/test;

// tests/Config.toml sets low `textDataLoaderLimits`. These tests check that `TextDataLoader.load()` applies them.

function loadError(string path) returns ai:Error {
    ai:TextDataLoader|ai:Error loader = new (path);
    if loader is ai:Error {
        test:assertFail(loader.message());
    }
    ai:Document[]|ai:Document|ai:Error result = loader.load();
    if result !is ai:Error {
        test:assertFail(string `Loading '${path}' should fail under the configured limits`);
    }
    return result;
}

function writeMarkdown(string content) returns string|error {
    string path = check file:createTemp(suffix = ".md");
    check io:fileWriteString(path, content);
    return path;
}

@test:Config {groups: ["document-loader"]}
function testTextDataLoaderLoadsFileWithinConfiguredLimits() returns error? {
    string path = check writeMarkdown("# Leave policy\n\nTwenty days a year.");
    ai:TextDataLoader loader = check new (path);
    ai:Document[]|ai:Document document = check loader.load();
    test:assertTrue(document is ai:Document);
    check file:remove(path);
}

@test:Config {groups: ["document-loader"]}
function testTextDataLoaderAppliesConfiguredMaxFileSize() returns error? {
    // 9,000 bytes, past maxFileSize (8192 bytes). The file size is checked before the text is read.
    string path = check writeMarkdown(string:'join("", ...from int i in 0 ..< 900 select "0123456789"));
    ai:Error err = loadError(path);
    test:assertTrue(err.message().includes("exceeds the maximum of 8192 bytes"), err.message());
    check file:remove(path);
}

@test:Config {groups: ["document-loader"]}
function testTextDataLoaderAppliesConfiguredMaxContentLength() returns error? {
    // Markdown is read in Ballerina; DOCX text is limited in the native parser. Both use maxContentLength (100).
    string path = check writeMarkdown(string:'join("", ...from int i in 0 ..< 20 select "0123456789"));
    ai:Error err = loadError(path);
    test:assertTrue(err.message().includes("exceeds the maximum of 100 characters"), err.message());
    check file:remove(path);

    err = loadError("resources/data-loader/LongText.docx");
    test:assertTrue(err.message().includes("exceeds the maximum of 100 characters"), err.message());
}

@test:Config {groups: ["document-loader"]}
function testTextDataLoaderAppliesConfiguredMaxEntrySize() {
    // A 1 KB DOCX whose document.xml expands to 30 KB, past maxEntrySize (10,000 bytes).
    ai:Error err = loadError("resources/data-loader/LargeEntry.docx");
    test:assertTrue(err.message().includes("expands to more than 10000 bytes"), err.message());
}

@test:Config {groups: ["document-loader"]}
function testTextDataLoaderAppliesConfiguredMaxExpandedSize() {
    // A 1 KB DOCX with three extra entries of 9,000 bytes each: every entry is within maxEntrySize (10,000 bytes),
    // but together they expand past maxExpandedSize (20,000 bytes).
    ai:Error err = loadError("resources/data-loader/LargePackage.docx");
    test:assertTrue(err.message().includes("expands to more than 20000 bytes"), err.message());
}
