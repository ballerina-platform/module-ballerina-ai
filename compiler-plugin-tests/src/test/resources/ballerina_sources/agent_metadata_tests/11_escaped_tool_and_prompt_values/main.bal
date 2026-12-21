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

isolated function customSearch(string query) returns string => "search result";

// String literals with escapes in the system prompt, a tool's `@display` and a tool config's name: the metadata must
// hold the values the program sees, not the escaped source text.
public isolated class EscapedToolsAgent {
    *ai:FixedTypedAgent;

    private final ai:Agent agent;

    public function init(ai:ModelProvider model) returns error? {
        self.agent = check new (
            systemPrompt = {role: "Say \"hi\"", instructions: "Read C:\\tools first."},
            model = model,
            tools = [
                self.createSchedule,
                {name: "search\u{54}ool", description: "Searches the web.", caller: customSearch}
            ]
        );
    }

    public isolated function run(string|ai:Prompt query, string sessionId = "default-session",
            ai:Context context = new) returns anydata|ai:Error => self.agent.run(query, sessionId, context);

    public isolated function trace(string|ai:Prompt query, string sessionId = "default-session",
            ai:Context context = new) returns ai:Trace|ai:Error => self.agent.run(query, sessionId, context);

    @display {label: "Create \"Schedule\"", iconPath: "icons\\schedule.png"}
    @ai:AgentTool
    isolated function createSchedule(string eventName) returns string => "scheduled";
}
