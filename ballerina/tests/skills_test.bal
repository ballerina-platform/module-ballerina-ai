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

import ballerina/file;
import ballerina/io;
import ballerina/jballerina.java;
import ballerina/os;
import ballerina/test;

const SKILLS_RESOURCES = "tests/resources/skills";
const SINGLE_SKILL_PATH = SKILLS_RESOURCES + "/single-skill";
const MULTI_SKILLS_PATH = SKILLS_RESOURCES + "/multi-skills";
const INVALID_SKILL_PATH = SKILLS_RESOURCES + "/invalid-skill";
const LENIENT_SKILL_PATH = SKILLS_RESOURCES + "/lenient-skill";
const DUPLICATE_SKILL_PATH = SKILLS_RESOURCES + "/duplicate";

final Skill & readonly inlineSkill = {
    name: "inline-skill",
    description: "An inline skill used for testing.",
    instructions: "Do inline things.",
    resources: {
        "references/notes.md": "Inline notes",
        "assets/data.json": "{}"
    }
};

@test:Config {groups: ["skills"]}
function testLoadSingleSkillDirectory() returns error? {
    map<SkillInfo> skills = check loadSkills([{path: SINGLE_SKILL_PATH}]);
    test:assertEquals(skills.keys(), ["single-skill"]);
    SkillInfo skill = skills.get("single-skill");
    test:assertEquals(skill.description, "A single skill used for testing. Use when testing skill loading.");
    test:assertTrue(skill.instructions.startsWith("# Single skill"));
    test:assertEquals(skill.resources, ["assets/template.csv", "references/guide.md"]);
    test:assertTrue(skill.baseDir is string);
}

@test:Config {groups: ["skills"]}
function testLoadParentDirectorySkipsInvalidAndNonSkillDirectories() returns error? {
    map<SkillInfo> skills = check loadSkills([{path: MULTI_SKILLS_PATH}]);
    test:assertEquals(skills.keys(), ["skill-a", "skill-b"]);
    test:assertEquals(skills.get("skill-a").resources, []);
}

@test:Config {groups: ["skills"]}
function testInvalidSingleSkillDirectoryFails() {
    map<SkillInfo>|Error skills = loadSkills([{path: INVALID_SKILL_PATH}]);
    if skills !is Error {
        test:assertFail("Expected an error for a skill without a description");
    }
    test:assertTrue(skills.message().includes("non-empty 'description'"), skills.message());
}

@test:Config {groups: ["skills"]}
function testMissingSkillPathFails() {
    map<SkillInfo>|Error skills = loadSkills([{path: SKILLS_RESOURCES + "/does-not-exist"}]);
    if skills !is Error {
        test:assertFail("Expected an error for a missing skill path");
    }
    test:assertTrue(skills.message().includes("does not exist"), skills.message());
}

@test:Config {groups: ["skills"]}
function testLocalSkillListsOnlyResourcesInsideTheSkill() returns error? {
    string root = check file:createTempDir();
    string outside = check file:joinPath(root, "outside");
    check file:createDir(outside);
    check io:fileWriteString(check file:joinPath(outside, "secret.md"), "secret");
    string skillDir = check file:joinPath(root, "linked-skill");
    string references = check file:joinPath(skillDir, "references");
    check file:createDir(references, file:RECURSIVE);
    check io:fileWriteString(check file:joinPath(skillDir, SKILL_FILE_NAME),
        "---\nname: linked-skill\ndescription: A skill with linked resources.\n---\n\nRead the references.");
    check io:fileWriteString(check file:joinPath(references, "rules.md"), "rules");
    // A link to a file outside the skill, a link to the whole outside directory, and a link that stays inside.
    boolean linked = createSymbolicLink(check file:joinPath(references, "secret.md"),
            check file:joinPath(outside, "secret.md"))
        && createSymbolicLink(check file:joinPath(skillDir, ASSETS_DIR), outside)
        && createSymbolicLink(check file:joinPath(references, "alias.md"), check file:joinPath(references, "rules.md"));
    if linked {
        map<SkillInfo> skills = check loadSkills([{path: skillDir}]);
        // The names of files outside the skill are not listed: reading them is refused, and the model must not see them.
        test:assertEquals(skills.get("linked-skill").resources, ["references/alias.md", "references/rules.md"]);
    }
    check file:remove(root, file:RECURSIVE);
}

// Creates a symbolic link with `ln -s`. Returns false unless a link was created: `ln` may be missing, and on Windows
// the `ln` of Git for Windows succeeds by copying the target, which would make the "outside" files part of the skill.
isolated function createSymbolicLink(string link, string target) returns boolean {
    os:Process|os:Error process = os:exec({value: "ln", arguments: ["-s", target, link]});
    if process is os:Error {
        return false;
    }
    int|os:Error exitCode = process.waitForExit();
    boolean|file:Error isLink = file:test(link, file:IS_SYMLINK);
    return exitCode is int && exitCode == 0 && isLink is boolean && isLink;
}

@test:Config {groups: ["skills"]}
function testEmptySkillDirectoryLoadsNoSkills() returns error? {
    string emptyDir = check file:createTempDir();
    map<SkillInfo> skills = check loadSkills([{path: emptyDir}]);
    test:assertEquals(skills.length(), 0);
    check file:remove(emptyDir);
}

@test:Config {groups: ["skills"]}
function testDuplicateSkillNamesKeepFirst() returns error? {
    map<SkillInfo> skills = check loadSkills([{path: MULTI_SKILLS_PATH}, {path: DUPLICATE_SKILL_PATH}]);
    test:assertEquals(skills.keys(), ["skill-a", "skill-b"]);
    test:assertEquals(skills.get("skill-a").description, "The first skill in a directory of skills.");
}

@test:Config {groups: ["skills"]}
function testSpecViolationsAreLenient() returns error? {
    map<SkillInfo> skills = check loadSkills([{path: LENIENT_SKILL_PATH}]);
    test:assertEquals(skills.keys(), ["Lenient_Name"]);
}

@test:Config {groups: ["skills"]}
function testLoadInlineSkill() returns error? {
    map<SkillInfo> skills = check loadSkills([inlineSkill]);
    SkillInfo skill = skills.get("inline-skill");
    test:assertEquals(skill.instructions, "Do inline things.");
    test:assertEquals(skill.resources, ["assets/data.json", "references/notes.md"]);
    test:assertTrue(skill.baseDir is ());
}

@test:Config {groups: ["skills"]}
function testInlineSkillWithEmptyNameFails() {
    map<SkillInfo>|Error skills = loadSkills([{name: " ", description: "A skill", instructions: "Do things."}]);
    if skills !is Error {
        test:assertFail("Expected an error for an inline skill with an empty name");
    }
    test:assertTrue(skills.message().includes("must not be empty"), skills.message());
}

@test:Config {groups: ["skills"], dataProvider: invalidSkillMdData}
function testParseInvalidSkillMd(string content, string expectedMessage) {
    ParsedSkillMd|Error metadata = parseSkillMd(content);
    if metadata !is Error {
        test:assertFail("Expected an error for invalid SKILL.md content");
    }
    test:assertTrue(metadata.message().includes(expectedMessage), metadata.message());
}

function invalidSkillMdData() returns string[][] => [
    ["# No frontmatter", "must start with YAML frontmatter"],
    ["---\nname: unclosed\ndescription: Never closed", "is not closed"],
    ["---\n- a\n- b\n---\nBody", "must be a YAML mapping"],
    ["---\nname: [unclosed\n---\nBody", "is not valid YAML"],
    ["---\nname: 1\ndescription: Numeric name\n---\nBody", "must be strings"],
    ["---\nname: no-description\n---\nBody", "non-empty 'description'"],
    ["---\ndescription: No name\n---\nBody", "must not be empty"],
    ["---\nname: ''\ndescription: Empty name\n---\nBody", "must not be empty"]
];

@test:Config {groups: ["skills"]}
function testParseSkillMd() returns error? {
    ParsedSkillMd metadata = check parseSkillMd("\r\n---\r\nname: my-skill\r\ndescription: Does things\r\n---\r\n\r\nLine 1\r\nLine 2\r\n");
    test:assertEquals(metadata, {name: "my-skill", description: "Does things", instructions: "Line 1\nLine 2"});
}

@test:Config {groups: ["skills"]}
function testSkillCatalogEscapesMetadata() returns error? {
    map<SkillInfo> skills = check loadSkills([{path: MULTI_SKILLS_PATH}]);
    string catalog = buildSkillCatalog(skills);
    test:assertTrue(catalog.startsWith("# Skills\nSkills contain the policies and procedures you must follow."));
    test:assertTrue(catalog.includes("<available_skills>\n  <skill>\n    <name>skill-a</name>"));
    test:assertTrue(catalog.includes(
        "<description>Handles &lt;tags&gt; &amp; \"quotes\" in descriptions.</description>"));
    test:assertTrue(catalog.endsWith("</skill>\n</available_skills>"));
}

@test:Config {groups: ["skills"]}
function testActivateLocalSkill() returns error? {
    SkillsToolKit toolKit = new (check loadSkills([{path: SINGLE_SKILL_PATH}]));
    string content = check toolKit.activateSkill("single-skill");
    test:assertTrue(content.startsWith("<skill_content name=\"single-skill\">\n# Single skill\n"));
    test:assertTrue(content.endsWith(string `</skill_content>

<skill_resources>
  <resource>assets/template.csv</resource>
  <resource>references/guide.md</resource>
</skill_resources>`));
}

@test:Config {groups: ["skills"]}
function testActivateSkillWithoutResources() returns error? {
    SkillsToolKit toolKit = new (check loadSkills([{path: MULTI_SKILLS_PATH}]));
    string content = check toolKit.activateSkill("skill-a");
    test:assertEquals(content, "<skill_content name=\"skill-a\">\nInstructions for skill A.\n</skill_content>");
}

@test:Config {groups: ["skills"]}
function testActivateUnknownSkill() returns error? {
    SkillsToolKit toolKit = new (check loadSkills([{path: MULTI_SKILLS_PATH}]));
    string|Error content = toolKit.activateSkill("unknown");
    if content !is Error {
        test:assertFail("Expected an error for an unknown skill");
    }
    test:assertEquals(content.message(), "Skill 'unknown' not found. Available skills: skill-a, skill-b");
}

@test:Config {groups: ["skills"]}
function testReadLocalSkillResource() returns error? {
    SkillsToolKit toolKit = new (check loadSkills([{path: SINGLE_SKILL_PATH}]));
    test:assertEquals(check toolKit.readSkillResource("single-skill", "references/guide.md"),
        "# Guide\n\nFollow the guide.\n");
    test:assertEquals(check toolKit.readSkillResource("single-skill", "assets/template.csv"), "name,amount\n");
}

@test:Config {groups: ["skills"]}
function testReadInlineSkillResource() returns error? {
    SkillsToolKit toolKit = new (check loadSkills([inlineSkill]));
    test:assertEquals(check toolKit.readSkillResource("inline-skill", "references/notes.md"), "Inline notes");
}

@test:Config {groups: ["skills"], dataProvider: rejectedResourceData}
function testRejectedSkillResource(string skillName, string resourcePath, string expectedMessage) returns error? {
    SkillsToolKit toolKit = new (check loadSkills([{path: SINGLE_SKILL_PATH}, inlineSkill]));
    string|Error content = toolKit.readSkillResource(skillName, resourcePath);
    if content !is Error {
        test:assertFail(string `Expected '${resourcePath}' to be rejected`);
    }
    test:assertTrue(content.message().includes(expectedMessage), content.message());
}

function rejectedResourceData() returns string[][] => [
    ["unknown", "references/guide.md", "Skill 'unknown' not found"],
    ["single-skill", "SKILL.md", "must start with 'references/' or 'assets/'"],
    ["single-skill", "references/../SKILL.md", "must not contain '..'"],
    ["single-skill", "references/..\\SKILL.md", "must not contain '..'"],
    ["single-skill", "references/nested/ignored.md", "is not available in skill 'single-skill'"],
    ["single-skill", "references/missing.md", "is not available in skill 'single-skill'"],
    ["inline-skill", "references/missing.md", "is not available in skill 'inline-skill'"]
];

@test:Config {groups: ["skills"]}
function testSystemPromptWithoutSkillsIsUnchanged() {
    test:assertEquals(getFomatedSystemPrompt({role: "Role", instructions: "Instructions"}),
        "# Role  \nRole  \n\n# Instructions  \nInstructions\n");
}

@test:Config {groups: ["skills"]}
function testAgentWithSkills() returns error? {
    SkillsMockLLM model = new;
    Agent agent = check new (
        systemPrompt = {role: "Skills Agent", instructions: "Use skills"},
        model = model,
        skills = [{path: SINGLE_SKILL_PATH}]
    );
    Trace trace = check agent.run("Use the single skill", td = Trace);

    test:assertEquals(trace.tools.map(tool => tool.name), [ACTIVATE_SKILL_TOOL, READ_SKILL_RESOURCE_TOOL]);
    string systemPrompt = model.getSystemPrompt();
    test:assertTrue(systemPrompt.includes("# Instructions  \nUse skills\n\n# Skills\n"), systemPrompt);
    test:assertTrue(systemPrompt.includes("<name>single-skill</name>"), systemPrompt);

    ChatAssistantMessage|ChatFunctionMessage|Error activation = trace.iterations[0].output[0];
    if activation !is ChatFunctionMessage {
        test:assertFail("Expected the first iteration to activate the skill");
    }
    test:assertEquals(activation.name, ACTIVATE_SKILL_TOOL);
    test:assertTrue((activation.content ?: "").startsWith("<skill_content name=\"single-skill\">"));

    ChatAssistantMessage|Error output = trace.output;
    if output !is ChatAssistantMessage {
        test:assertFail("Expected a final answer");
    }
    test:assertEquals(output.content, "Skill activated");
}

@test:Config {groups: ["skills"]}
function testAgentWithoutSkillsAddsNothing() returns error? {
    SkillsMockLLM model = new;
    Agent agent = check new (
        systemPrompt = {role: "Plain Agent", instructions: "No skills"},
        model = model,
        tools = [searchTool]
    );
    Trace trace = check agent.run("Hello", td = Trace);

    test:assertEquals(trace.tools.map(tool => tool.name), ["Search"]);
    test:assertEquals(model.getSystemPrompt(), "# Role  \nPlain Agent  \n\n# Instructions  \nNo skills\n");
}

@test:Config {groups: ["skills"]}
function testAgentWithEmptySkillsAddsNothing() returns error? {
    SkillsMockLLM model = new;
    Agent agent = check new (
        systemPrompt = {role: "Plain Agent", instructions: "No skills"},
        model = model,
        skills = []
    );
    Trace trace = check agent.run("Hello", td = Trace);

    test:assertEquals(trace.tools.length(), 0);
    test:assertFalse(model.getSystemPrompt().includes("# Skills"));
}

@test:Config {groups: ["skills"]}
function testUserToolClashingWithSkillToolFails() {
    Agent|Error agent = new (
        systemPrompt = {role: "Agent", instructions: "Instructions"},
        model = new SkillsMockLLM(),
        tools = [{name: ACTIVATE_SKILL_TOOL, description: "Clashes with the skill tool", caller: clashingTool}],
        skills = [inlineSkill]
    );
    if agent !is Error {
        test:assertFail("Expected agent initialization to fail on a duplicate tool name");
    }
    test:assertTrue(agent.message().includes("duplicate tool name"), agent.message());
}

@test:Config {groups: ["skills"]}
function testAgentWithInvalidSkillSourceFails() {
    Agent|Error agent = new (
        systemPrompt = {role: "Agent", instructions: "Instructions"},
        model = new SkillsMockLLM(),
        skills = [{path: SKILLS_RESOURCES + "/does-not-exist"}]
    );
    if agent !is Error {
        test:assertFail("Expected agent initialization to fail for a missing skill path");
    }
    test:assertTrue(agent.message().includes("does not exist"), agent.message());
}

isolated function clashingTool() returns string => "clash";

// Activates the `single-skill` skill when skill tools are available, then answers once a tool result
// is in the history. Records the system prompt it receives so tests can assert on it.
isolated client class SkillsMockLLM {
    *ModelProvider;

    private string systemPrompt = "";
    private final string skillName;

    isolated function init(string skillName = "single-skill") {
        self.skillName = skillName;
    }

    isolated remote function chat(ChatMessage[]|ChatUserMessage messages, ChatCompletionFunctions[] tools = [],
            string? stop = ()) returns ChatAssistantMessage|Error {
        if messages is ChatMessage[] {
            foreach ChatMessage message in messages {
                if message is ChatSystemMessage {
                    lock {
                        self.systemPrompt = message.content.toString();
                    }
                }
            }
        }
        if messages is ChatMessage[] && messages[messages.length() - 1] is ChatFunctionMessage {
            return {role: ASSISTANT, content: "Skill activated"};
        }
        if tools.some(tool => tool.name == ACTIVATE_SKILL_TOOL) {
            return {
                role: ASSISTANT,
                toolCalls: [{name: ACTIVATE_SKILL_TOOL, arguments: {name: self.skillName}, id: "call-1"}]
            };
        }
        return {role: ASSISTANT, content: "No skills available"};
    }

    isolated remote function generate(Prompt prompt, typedesc<anydata> td = <>) returns td|Error = external;

    isolated remote function chatAsStream(ChatMessage[]|ChatUserMessage messages, ChatCompletionFunctions[] tools = [],
            string? stop = ()) returns stream<ChatMessageChunk, Error?>|Error {
        return error Error("chatAsStream not implemented in SkillsMockLLM");
    }

    isolated remote function generateAsStream(Prompt prompt) returns stream<string, Error?>|Error {
        return error Error("generateAsStream not implemented in SkillsMockLLM");
    }

    isolated function getSystemPrompt() returns string {
        lock {
            return self.systemPrompt;
        }
    }
}

@test:Config {groups: ["skills"]}
function testActivateSkillEscapesNameAttribute() returns error? {
    SkillsToolKit toolKit = new (check loadSkills([{name: "a\"b", description: "Quoted name", instructions: "Body"}]));
    test:assertEquals(check toolKit.activateSkill("a\"b"), "<skill_content name=\"a&quot;b\">\nBody\n</skill_content>");
}

@test:Config {groups: ["skills"]}
function testReadBinarySkillResource() returns error? {
    SkillsToolKit toolKit = new (check loadSkills([{path: SKILLS_RESOURCES + "/binary-skill"}]));
    test:assertTrue((check toolKit.activateSkill("binary-skill")).includes("<resource>assets/logo.png</resource>"));
    string|Error content = toolKit.readSkillResource("binary-skill", "assets/logo.png");
    if content !is Error {
        test:assertFail("Expected an error when reading a binary resource");
    }
    test:assertEquals(content.message(),
        "Resource 'assets/logo.png' of skill 'binary-skill' is a binary file and cannot be returned as text");
}

@test:Config {groups: ["skills"], dataProvider: invalidPackagedSkillPathData}
function testInvalidPackagedSkillPathFails(string resourcePath) {
    map<SkillInfo>|Error skills = loadSkills([{resourcePath}]);
    if skills !is Error {
        test:assertFail(string `Expected an error for packaged skill path '${resourcePath}'`);
    }
    test:assertTrue(skills.message().startsWith("Invalid packaged skill path"), skills.message());
}

function invalidPackagedSkillPathData() returns string[][] => [
    [""],
    ["/"],
    ["/ai_tests/skills"],
    ["../outside/skills"],
    ["pkg/../../skills"],
    ["pkg\\agent\\skills"]
];

@test:Config {groups: ["skills"]}
function testMissingPackagedSkillPathFails() {
    map<SkillInfo>|Error skills = loadSkills([{resourcePath: "no_such_package/agent/skills"}]);
    if skills !is Error {
        test:assertFail("Expected an error for a packaged skill path that is not in the resources directory");
    }
    test:assertEquals(skills.message(),
        "Packaged skill path 'no_such_package/agent/skills' does not exist in the 'resources' directory");
}

// A packaged skill. `bal test` puts the package's own `resources` directory on the class path, but the `ai` package
// must not ship test fixtures, so these tests put a directory that holds the fixture on the class path instead.
// A native image has no class path, so these tests are in the `packaged` group, which the GraalVM build disables.
const PACKAGED_CLASS_PATH_ENTRY = SKILLS_RESOURCES + "/../packaged";
const PACKAGED_SKILL_PATH = "ai_tests/skills/packaged-skill";
const CLASS_PATH_PROPERTY = "java.class.path";

@test:Config {groups: ["skills", "packaged"]}
function testReadPackagedSkillResource() returns error? {
    string? classPath = check setPackagedClassPath();
    map<SkillInfo> & readonly|Error skills = loadSkills([{resourcePath: PACKAGED_SKILL_PATH}]);
    string|Error content = skills is Error ? skills
        : new SkillsToolKit(skills).readSkillResource("packaged-skill", "references/guide.md");
    restoreClassPath(classPath);
    test:assertEquals(check content, "# Packaged guide\n\nFollow the packaged guide.\n");
}

@test:Config {groups: ["skills", "packaged"], dataProvider: rejectedPackagedResourceData}
function testRejectedPackagedSkillResource(string resourcePath, string expectedMessage) returns error? {
    string? classPath = check setPackagedClassPath();
    map<SkillInfo> & readonly|Error skills = loadSkills([{resourcePath: PACKAGED_SKILL_PATH}]);
    string|Error content = skills is Error ? skills
        : new SkillsToolKit(skills).readSkillResource("packaged-skill", resourcePath);
    restoreClassPath(classPath);
    _ = check skills;
    if content !is Error {
        test:assertFail(string `Expected '${resourcePath}' to be rejected`);
    }
    test:assertTrue(content.message().includes(expectedMessage), content.message());
}

function rejectedPackagedResourceData() returns string[][] => [
    ["../x", "must start with 'references/' or 'assets/'"],
    ["references/../../x", "must not contain '..'"],
    ["references/..\\..\\x", "must not contain '..'"],
    ["references/nested/ignored.md", "is not available in skill 'packaged-skill'"],
    ["references/unlisted.md", "is not available in skill 'packaged-skill'"]
];

@test:Config {groups: ["skills", "packaged"]}
function testReadBinaryPackagedSkillResource() returns error? {
    string? classPath = check setPackagedClassPath();
    map<SkillInfo> & readonly|Error skills = loadSkills([{resourcePath: PACKAGED_SKILL_PATH}]);
    string|Error content = skills is Error ? skills
        : new SkillsToolKit(skills).readSkillResource("packaged-skill", "assets/logo.png");
    restoreClassPath(classPath);
    test:assertEquals((check skills).get("packaged-skill").resources, ["assets/logo.png", "references/guide.md"]);
    if content !is Error {
        test:assertFail("Expected an error when reading a binary resource");
    }
    test:assertEquals(content.message(),
        "Resource 'assets/logo.png' of skill 'packaged-skill' is a binary file and cannot be returned as text");
}

@test:Config {groups: ["skills", "packaged"]}
function testPackagedSkillResourceIsReadFromTheClassPathOnly() returns error? {
    string? classPath = check setPackagedClassPath();
    map<SkillInfo> & readonly|Error skills = loadSkills([{resourcePath: PACKAGED_SKILL_PATH}]);
    restoreClassPath(classPath);
    // The skill was listed from the fixture directory; once it is off the class path, its files can't be read.
    string|Error content = new SkillsToolKit(check skills).readSkillResource("packaged-skill", "references/guide.md");
    if content !is Error {
        test:assertFail("Expected an error when the skill is no longer on the class path");
    }
    test:assertEquals(content.message(), "Failed to read resource 'references/guide.md' of skill 'packaged-skill'");
}

const PACKAGED_SKILLS_DIR_PATH = "ai_tests/skills";

@test:Config {groups: ["skills", "packaged"]}
function testLoadPackagedDirectoryOfSkills() returns error? {
    string? classPath = check setPackagedClassPath();
    map<SkillInfo> & readonly|Error skills = loadSkills([{resourcePath: PACKAGED_SKILLS_DIR_PATH}]);
    restoreClassPath(classPath);
    map<SkillInfo> & readonly loaded = check skills;
    // broken-skill has no frontmatter and not-a-skill has no SKILL.md: both are skipped.
    test:assertEquals(loaded.keys().sort(), ["packaged-skill", "second-skill"]);
    test:assertEquals(loaded.get("packaged-skill").resources, ["assets/logo.png", "references/guide.md"]);
    test:assertEquals(loaded.get("second-skill").resources, []);
    test:assertEquals(loaded.get("second-skill").description,
        "A second packaged skill, used for testing a directory of skills.");
}

@test:Config {groups: ["skills", "packaged"]}
function testReadResourceOfSkillInPackagedDirectory() returns error? {
    string? classPath = check setPackagedClassPath();
    map<SkillInfo> & readonly|Error skills = loadSkills([{resourcePath: PACKAGED_SKILLS_DIR_PATH}]);
    string|Error content = skills is Error ? skills
        : new SkillsToolKit(skills).readSkillResource("packaged-skill", "references/guide.md");
    restoreClassPath(classPath);
    test:assertEquals(check content, "# Packaged guide\n\nFollow the packaged guide.\n");
}

@test:Config {groups: ["skills", "packaged"]}
function testAgentWithPackagedSkill() returns error? {
    string? classPath = check setPackagedClassPath();
    SkillsMockLLM model = new ("packaged-skill");
    Agent|Error agent = new (
        systemPrompt = {role: "Skills Agent", instructions: "Use skills"},
        model = model,
        skills = [{resourcePath: PACKAGED_SKILL_PATH}]
    );
    Trace|Error trace = agent is Error ? agent : agent.run("Use the packaged skill", td = Trace);
    restoreClassPath(classPath);

    Trace result = check trace;
    string systemPrompt = model.getSystemPrompt();
    test:assertTrue(systemPrompt.includes("<name>packaged-skill</name>"), systemPrompt);
    ChatAssistantMessage|ChatFunctionMessage|Error activation = result.iterations[0].output[0];
    if activation !is ChatFunctionMessage {
        test:assertFail("Expected the first iteration to activate the packaged skill");
    }
    test:assertEquals(activation.name, ACTIVATE_SKILL_TOOL);
    string content = activation.content ?: "";
    test:assertTrue(content.startsWith("<skill_content name=\"packaged-skill\">"), content);
    test:assertTrue(content.includes("Read `references/guide.md`."), content);
    // The packaged files are listed for the model to read.
    test:assertTrue(content.includes("<resource>references/guide.md</resource>"), content);
    test:assertTrue(content.includes("<resource>assets/logo.png</resource>"), content);
}

# Puts the directory that holds the packaged test skill on the class path, in place of the current class path.
#
# + return - The current class path, to restore with `restoreClassPath`
function setPackagedClassPath() returns string?|error {
    string entry = check file:getAbsolutePath(PACKAGED_CLASS_PATH_ENTRY);
    string? classPath = java:toString(getSystemProperty(java:fromString(CLASS_PATH_PROPERTY)));
    _ = setSystemProperty(java:fromString(CLASS_PATH_PROPERTY), java:fromString(entry));
    return classPath;
}

function restoreClassPath(string? classPath) {
    _ = setSystemProperty(java:fromString(CLASS_PATH_PROPERTY), java:fromString(classPath ?: ""));
}

isolated function getSystemProperty(handle key) returns handle = @java:Method {
    'class: "java.lang.System",
    name: "getProperty"
} external;

isolated function setSystemProperty(handle key, handle value) returns handle = @java:Method {
    'class: "java.lang.System",
    name: "setProperty"
} external;
