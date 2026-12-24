// Copyright (c) 2025 WSO2 LLC. (http://www.wso2.com).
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

import ballerina/jballerina.java;

# Configurable for WSO2 provider.
configurable Wso2ProviderConfig? wso2ProviderConfig = ();

isolated function init() returns Error? {
    TextDataLoaderLimits {maxFileSize, maxContentLength, maxEntrySize, maxExpandedSize} = textDataLoaderLimits;
    if maxFileSize <= 0 || maxContentLength <= 0 || maxEntrySize <= 0 || maxExpandedSize <= 0 {
        return error Error("Every limit in 'textDataLoaderLimits' must be positive");
    }
    Wso2ProviderConfig? config = wso2ProviderConfig;
    if config is () {
        defaultModelProvider = ();
        defaultEmbeddingProvider = ();
    } else {
        Wso2ProviderConfig {serviceUrl, accessToken} = config;
        defaultModelProvider = check new (serviceUrl, accessToken);
        defaultEmbeddingProvider = check new (serviceUrl, accessToken);
    }

    setModule();
}

isolated function setModule() = @java:Method {
    'class: "io.ballerina.stdlib.ai.ModuleUtils"
} external;
