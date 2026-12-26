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

import ballerina/crypto;
import ballerina/test;

@test:Config
function testPkceVerifier() {
    map<boolean> seen = {};
    foreach int i in 0 ..< 100 {
        string verifier = generateVerifier(64);
        test:assertEquals(verifier.length(), 64);
        test:assertTrue(verifier.matches(re `[A-Za-z0-9._~-]+`), string `unexpected characters in ${verifier}`);
        test:assertFalse(seen.hasKey(verifier), "a PKCE verifier was generated twice");
        seen[verifier] = true;
    }
}

@test:Config
function testPkceVerifierUsesWholeCharset() {
    // 6400 characters from a 66-character set: every character, including the first and the last, must appear.
    map<boolean> used = {};
    foreach int i in 0 ..< 100 {
        foreach string:Char c in generateVerifier(64) {
            used[c] = true;
        }
    }
    foreach string:Char c in PKCE_CODE_VERIFIER_CHARSET {
        test:assertTrue(used.hasKey(c), string `character '${c}' was never generated`);
    }
}

@test:Config
function testPkceChallenge() {
    Pkce pkce = generatePkce();
    test:assertEquals(pkce.challenge, base64UrlEncode(crypto:hashSha256(pkce.verifier.toBytes())));
}
