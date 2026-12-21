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

const string TWO_LINE_NAME = "first\nsecond";
const string CONTROL_PATH = "./skills\r\n\tv2";
const string BELL_NAME = "bell\u{7}";
const string TWO_LINE_INSTRUCTIONS = "Help customers.\nBe brief.";

// String literals with escapes: the metadata must hold the values the program sees, not the escaped source text.
public isolated class EscapedSkillsAgent {
    *ai:FixedTypedAgent;

    private final ai:Agent agent;

    public function init(ai:ModelProvider model) returns error? {
        self.agent = check new (
            systemPrompt = {role: "Support Agent", instructions: TWO_LINE_INSTRUCTIONS},
            model = model,
            skills = [
                {path: "C:\\skills"},
                {resourcePath: "support/\u{61}gent/skills"},
                {name: "say \"hi\"", description: "Greets.", instructions: "Say hi."},
                {name: TWO_LINE_NAME, description: "Two lines.", instructions: "Read both lines."},
                {path: CONTROL_PATH},
                {name: BELL_NAME, description: "Rings.", instructions: "Ring once."}
            ]
        );
    }

    public isolated function run(string|ai:Prompt query, string sessionId = "default-session",
            ai:Context context = new) returns anydata|ai:Error => self.agent.run(query, sessionId, context);

    public isolated function trace(string|ai:Prompt query, string sessionId = "default-session",
            ai:Context context = new) returns ai:Trace|ai:Error => self.agent.run(query, sessionId, context);
}
