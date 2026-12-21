/*
 * Copyright (c) 2026, WSO2 LLC. (http://www.wso2.com).
 *
 * WSO2 LLC. licenses this file to you under the Apache License,
 * Version 2.0 (the "License"); you may not use this file except
 * in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing,
 * software distributed under the License is distributed on an
 * "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
 * KIND, either express or implied. See the License for the
 * specific language governing permissions and limitations
 * under the License.
 */

package io.ballerina.stdlib.ai.compiler;

import io.ballerina.projects.DiagnosticResult;
import io.ballerina.projects.Document;
import io.ballerina.projects.DocumentId;
import io.ballerina.projects.Module;
import io.ballerina.projects.ProjectEnvironmentBuilder;
import io.ballerina.projects.directory.BuildProject;
import io.ballerina.projects.environment.Environment;
import io.ballerina.projects.environment.EnvironmentBuilder;
import org.testng.Assert;
import org.testng.annotations.Test;

import java.nio.file.Path;
import java.nio.file.Paths;

/**
 * Tests that the compiler plugin attaches an `@ai:AgentMetadata` annotation, listing the statically identifiable tool
 * names, to custom agent definitions (classes implementing `ai:AgentType`).
 * <p>
 * Note: there is no test for an `ai:DependentlyTypedAgent` subtype because its `run` method is dependently-typed and
 * therefore cannot be implemented in user code (it would have to be `external`).
 */
public class AgentMetadataModificationTest {

    private static final Path RESOURCE_DIRECTORY = Paths.get("src", "test", "resources",
            "ballerina_sources", "agent_metadata_tests").toAbsolutePath();
    private static final Path DISTRIBUTION_PATH = Paths.get("../", "target", "ballerina-runtime").toAbsolutePath();

    @Test
    public void testAgentMetadataAnnotationForCustomAgent() {
        String modifiedSource = getModifiedSourceForProject("01_custom_agent_basic");
        // The object method tool, the module-level function tool, and the inline ToolConfig tool — with the
        // `@display` label/icon read syntactically (self.method) and via the symbol API (module function).
        Assert.assertTrue(modifiedSource.contains(
                        "{name: \"createSchedule\", kind: ai:FUNCTION_TOOL, label: \"Create Schedule\"}"),
                "Expected the object method tool with its @display label (read syntactically)");
        Assert.assertTrue(modifiedSource.contains(
                        "{name: \"coordinateSpeakers\", kind: ai:FUNCTION_TOOL, label: \"Coordinate Speakers\", "
                                + "icon: \"speakers.png\"}"),
                "Expected the module-level function tool with its @display label and icon (read via symbol)");
        Assert.assertTrue(modifiedSource.contains("{name: \"searchTool\", kind: ai:FUNCTION_TOOL}"),
                "Expected the inline ToolConfig tool with no display info");
        // The model and the memory are both injected through `init` parameters; the metadata records each
        // parameter's name so consumers know which constructor inputs supply them.
        Assert.assertTrue(modifiedSource.contains(
                        "modelProvider: {parameterName: \"model\"}, memory: {parameterName: \"chatMemory\"}"),
                "Expected the init parameter names supplying the model and the memory to be recorded");
        // The inline system prompt uses plain string literals, so it is extracted into the metadata.
        Assert.assertTrue(modifiedSource.contains("systemPrompt: {role: \"Event Schedule Manager\", "
                        + "instructions: \"Organize the event schedule.\"}"),
                "Expected the inline literal system prompt to be extracted");
        // The class has no `@display`, so one is synthesized with the label defaulting to the class name and
        // the metadata recorded under the `agentMetadata` field.
        Assert.assertTrue(modifiedSource.contains("@display {label: \"SchedulerAgent\", agentMetadata: {tools: ["),
                "Expected a synthesized @display with the class name as label, carrying the agentMetadata field");
    }

    @Test
    public void testAgentMetadataAnnotationWithToolKit() {
        String modifiedSource = getModifiedSourceForProject("02_custom_agent_with_toolkit");
        Assert.assertTrue(modifiedSource.contains("{name: \"getDiscounts\", kind: ai:FUNCTION_TOOL}"),
                "Expected the function tool to be listed");
        Assert.assertTrue(modifiedSource.contains("{name: \"toolKit\", kind: ai:TOOLKIT}"),
                "Expected the non-MCP toolkit to be listed by its variable name with kind TOOLKIT");
        // `SalesAgent` already has `@display {label: "Sales"}`, so the plugin merges `agentMetadata` into it
        // and preserves the existing label.
        Assert.assertTrue(modifiedSource.contains(
                        "@display {label: \"Sales\", agentMetadata: {tools: [{name: \"toolKit\", kind: ai:TOOLKIT}, "
                                + "{name: \"getDiscounts\", kind: ai:FUNCTION_TOOL}], "
                                + "systemPrompt: {role: \"Sales Agent\", instructions: \"Promote sales.\"}, "
                                + "modelProvider: {parameterName: \"model\"}}}"),
                "Expected the agentMetadata field to be merged into the existing @display, keeping its label");
        // `ToolKitOnlyAgent` has no `@display`, so one is synthesized with the class name as label.
        Assert.assertTrue(modifiedSource.contains(
                        "@display {label: \"ToolKitOnlyAgent\", agentMetadata: {tools: ["
                                + "{name: \"toolKit\", kind: ai:TOOLKIT}], "
                                + "systemPrompt: {role: \"Sales Agent\", instructions: \"Promote sales.\"}, "
                                + "modelProvider: {parameterName: \"model\"}}}"),
                "Expected the toolkit-only agent to list just the toolkit and its model parameter");
        // Both agents resolve to the same prompt text: one uses inline literals, the other references the
        // SALES_ROLE constant — so two occurrences prove the const reference was resolved.
        Assert.assertEquals(countOccurrences(modifiedSource,
                        "systemPrompt: {role: \"Sales Agent\", instructions: \"Promote sales.\"}"), 2,
                "Expected the const-referenced role to be resolved to its value for the second agent");
    }

    @Test
    public void testNoAgentMetadataAnnotationForNonAgentClass() {
        String modifiedSource = getModifiedSourceForProject("03_non_agent_class");
        Assert.assertFalse(modifiedSource.contains("agentMetadata"),
                "No agentMetadata should be recorded for a class that does not implement ai:AgentType");
    }

    @Test
    public void testUserWrittenAgentMetadataAnnotationIsPreserved() {
        String modifiedSource = getModifiedSourceForProject("04_user_written_annotation");
        Assert.assertTrue(modifiedSource.contains(
                        "@display {label: \"Weather\", agentMetadata: {tools: [{name: \"manuallyListedTool\", "
                                + "kind: ai:FUNCTION_TOOL}]}}"),
                "Expected the user-written agentMetadata field within @display to be preserved");
        Assert.assertFalse(agentMetadataAnnotation(modifiedSource).contains("reportWeather"),
                "The generated tool list must not overwrite the user-written agentMetadata");
    }

    @Test
    public void testAgentMetadataAnnotationWithAliasedImport() {
        String modifiedSource = getModifiedSourceForProject("05_aliased_import");
        // The instructions use an interpolation-free string template, which still resolves statically. The
        // `@display` annotation itself is a language built-in (always unqualified), but the enum members
        // inside the record use the aliased `ballerina/ai` prefix.
        Assert.assertTrue(modifiedSource.contains(
                        "@display {label: \"MathAgent\", agentMetadata: {tools: [{name: \"answerMath\", kind: " +
                                "intelligence:FUNCTION_TOOL}], systemPrompt: {role: \"Math Tutor\", " +
                                "instructions: \"Answer math questions.\"}, " +
                                "modelProvider: {parameterName: \"model\"}}}"),
                "Expected the enum members inside agentMetadata to use the aliased ballerina/ai prefix");
    }

    @Test
    public void testAgentMetadataAnnotationWithExplicitNewQualifiedAndMcp() {
        String modifiedSource = getModifiedSourceForProject("06_explicit_new_and_qualified");
        Assert.assertTrue(modifiedSource.contains("{name: \"localTool\", kind: ai:FUNCTION_TOOL}"),
                "Expected the module-level function tool");
        // The cross-module tool's @display label is read across the module boundary (const annotation).
        Assert.assertTrue(modifiedSource.contains(
                        "{name: \"remoteLookup\", kind: ai:FUNCTION_TOOL, label: \"Remote Lookup\"}"),
                "Expected the qualified cross-module tool with its @display label read across modules");
        Assert.assertTrue(modifiedSource.contains("{name: \"inlineNamed\", kind: ai:FUNCTION_TOOL}"),
                "Expected the inline ToolConfig tool");
        Assert.assertTrue(modifiedSource.contains("{name: \"weatherMcp\", kind: ai:MCP_TOOLKIT}"),
                "Expected the MCP toolkit variable, named after the variable, with kind MCP_TOOLKIT");
        Assert.assertTrue(modifiedSource.contains("{name: \"McpToolKit\", kind: ai:MCP_TOOLKIT}"),
                "Expected the inline MCP toolkit, named after its type, with kind MCP_TOOLKIT");
        String annotation = agentMetadataAnnotation(modifiedSource);
        Assert.assertFalse(annotation.contains("fromVariable"),
                "A ToolConfig variable cannot be resolved statically and must be skipped");
        Assert.assertFalse(annotation.contains("computed"),
                "An inline ToolConfig with a non-literal name must be skipped");
        // The model is an `init` parameter, but the memory is constructed inline — only the model is
        // recorded as injectable.
        Assert.assertTrue(annotation.contains("modelProvider: {parameterName: \"model\"}"),
                "Expected the init parameter supplying the model to be recorded");
        Assert.assertFalse(annotation.contains("memory:"),
                "A memory constructed inline (not an init parameter) must not be recorded");
    }

    @Test
    public void testAgentMetadataAnnotationWithSkills() {
        String modifiedSource = getModifiedSourceForProject("08_custom_agent_with_skills");
        // A literal (const-referenced) path, a `LocalSkillSource` variable, a literal packaged resource path, a
        // `PackagedSkillSource` variable, an `ai:Skill` variable, and an inline skill with a literal name are
        // recorded in order. The local source whose path comes from a function call
        // cannot be resolved statically and is skipped.
        Assert.assertTrue(modifiedSource.contains(
                        "@display {label: \"SupportAgent\", agentMetadata: {tools: [], skills: ["
                                + "{kind: ai:LOCAL_SKILL_SOURCE, path: \"./skills\"}, "
                                + "{kind: ai:LOCAL_SKILL_SOURCE, name: \"sharedSkills\"}, "
                                + "{kind: ai:PACKAGED_SKILL_SOURCE, path: "
                                + "\"support/supportAgent/skills/refunds\"}, "
                                + "{kind: ai:PACKAGED_SKILL_SOURCE, name: \"policySkills\"}, "
                                + "{kind: ai:INLINE_SKILL, name: \"toneSkill\"}, "
                                + "{kind: ai:INLINE_SKILL, name: \"escalation\"}], "
                                + "systemPrompt: {role: \"Support Agent\", instructions: \"Help customers.\"}, "
                                + "modelProvider: {parameterName: \"model\"}}}"),
                "Expected the statically identifiable skill entries to be recorded in agentMetadata");
        Assert.assertFalse(agentMetadataAnnotation(modifiedSource).contains("dynamic-skills"),
                "A skill source whose path is not statically known must be skipped");
    }

    @Test
    public void testAgentMetadataAnnotationDecodesStringLiterals() {
        String modifiedSource = getModifiedSourceForProject("09_escaped_skill_values");
        // The Windows path, the quoted name and the code point escape in the resource path are each decoded, then
        // escaped once, so the generated literal has the value the program loads. A constant's line breaks, tabs and
        // other control characters are escaped, not replaced with a space.
        Assert.assertTrue(agentMetadataAnnotation(modifiedSource).contains("skills: ["
                        + "{kind: ai:LOCAL_SKILL_SOURCE, path: \"C:\\\\skills\"}, "
                        + "{kind: ai:PACKAGED_SKILL_SOURCE, path: \"support/agent/skills\"}, "
                        + "{kind: ai:INLINE_SKILL, name: \"say \\\"hi\\\"\"}, "
                        + "{kind: ai:INLINE_SKILL, name: \"first\\nsecond\"}, "
                        + "{kind: ai:LOCAL_SKILL_SOURCE, path: \"./skills\\r\\n\\tv2\"}, "
                        + "{kind: ai:INLINE_SKILL, name: \"bell\\u{7}\"}]"),
                "Expected the decoded skill values in agentMetadata: " + agentMetadataAnnotation(modifiedSource));
        // A system prompt from a constant keeps its line break too.
        Assert.assertTrue(agentMetadataAnnotation(modifiedSource).contains(
                        "systemPrompt: {role: \"Support Agent\", instructions: \"Help customers.\\nBe brief.\"}"),
                "Expected the escaped line break in the system prompt: " + agentMetadataAnnotation(modifiedSource));
    }

    @Test
    public void testAgentMetadataAnnotationDecodesToolAndPromptLiterals() {
        String modifiedSource = getModifiedSourceForProject("11_escaped_tool_and_prompt_values");
        String metadata = agentMetadataAnnotation(modifiedSource);
        // The tool's @display label and icon path, the tool config's name (a code point escape) and the system prompt
        // are decoded, then escaped once, so each generated literal has the value the program sees.
        Assert.assertTrue(metadata.contains("{name: \"createSchedule\", kind: ai:FUNCTION_TOOL, "
                        + "label: \"Create \\\"Schedule\\\"\", icon: \"icons\\\\schedule.png\"}"),
                "Expected the decoded @display label and icon: " + metadata);
        Assert.assertTrue(metadata.contains("{name: \"searchTool\", kind: ai:FUNCTION_TOOL}"),
                "Expected the decoded tool config name: " + metadata);
        Assert.assertTrue(metadata.contains("systemPrompt: {role: \"Say \\\"hi\\\"\", "
                        + "instructions: \"Read C:\\\\tools first.\"}"),
                "Expected the decoded system prompt: " + metadata);
    }

    @Test
    public void testAgentMetadataAnnotationWithShorthandFields() {
        String modifiedSource = getModifiedSourceForProject("10_shorthand_skill_fields");
        // `{path}` is `{path: path}`: a shorthand field's value is the constant of the same name, so each entry and the
        // system prompt are recorded, as they would be with the field written out.
        Assert.assertTrue(agentMetadataAnnotation(modifiedSource).contains("skills: ["
                        + "{kind: ai:LOCAL_SKILL_SOURCE, path: \"./skills\"}, "
                        + "{kind: ai:PACKAGED_SKILL_SOURCE, path: \"support/supportAgent/skills\"}, "
                        + "{kind: ai:INLINE_SKILL, name: \"faq\"}], "
                        + "systemPrompt: {role: \"Support Agent\", instructions: \"Answer from the FAQ.\"}"),
                "Expected the shorthand skill fields in agentMetadata: " + agentMetadataAnnotation(modifiedSource));
    }

    @Test
    public void testAgentMetadataAnnotationWithQuotedFieldNames() {
        String modifiedSource = getModifiedSourceForProject("12_quoted_skill_fields");
        // `'path` is a quoted identifier for `path`, so these fields are read as if written without the quote.
        Assert.assertTrue(agentMetadataAnnotation(modifiedSource).contains("skills: ["
                        + "{kind: ai:LOCAL_SKILL_SOURCE, path: \"./skills\"}, "
                        + "{kind: ai:PACKAGED_SKILL_SOURCE, path: \"support/supportAgent/skills\"}, "
                        + "{kind: ai:INLINE_SKILL, name: \"faq\"}], "
                        + "systemPrompt: {role: \"Support Agent\", instructions: \"Help customers.\"}"),
                "Expected the quoted fields in agentMetadata: " + agentMetadataAnnotation(modifiedSource));
    }

    @Test
    public void testInvalidUnicodeEscapeIsReportedNotThrown() {
        // An empty, out-of-range or non-hex code point escape is a compile error; the plugin still runs on the
        // literal, and must leave the compiler to report it rather than fail.
        BuildProject project = BuildProject.load(getEnvironmentBuilder(),
                RESOURCE_DIRECTORY.resolve("13_invalid_unicode_escape"));
        DiagnosticResult pluginDiagnostics = project.currentPackage().runCodeGenAndModifyPlugins();
        Assert.assertTrue(pluginDiagnostics.errors().stream()
                        .noneMatch(error -> error.message().contains("Exception")),
                "Expected no exception from the compiler plugin: " + pluginDiagnostics.errors());
        DiagnosticResult compilation = project.currentPackage().getCompilation().diagnosticResult();
        Assert.assertTrue(compilation.errors().stream()
                        .anyMatch(error -> error.message().contains("escape")),
                "Expected the compiler to report the invalid escapes: " + compilation.errors());
    }

    @Test
    public void testAgentMetadataAnnotationForEdgeCases() {
        String modifiedSource = getModifiedSourceForProject("07_edge_cases");
        // `tools = <variable>` is not a list literal, so no tools are read, but the model parameter is still
        // recorded for the dynamic-tools agent. Its prompt template has an interpolation, so this exact
        // match also verifies that no systemPrompt field is generated.
        Assert.assertTrue(modifiedSource.contains(
                        "@display {label: \"DynamicToolsAgent\", agentMetadata: {tools: [], "
                                + "modelProvider: {parameterName: \"model\"}}}"),
                "Expected an empty tools annotation with the model parameter for the dynamic-tools agent");
        // The directly-implemented agent has no `init`, so it has no tools and no injectable model/memory.
        Assert.assertTrue(modifiedSource.contains(
                        "@display {label: \"StaticAnswerAgent\", agentMetadata: {tools: []}}"),
                "Expected a bare empty agentMetadata for the agent with no init method");
        // The agent that already had a `@Labelled` annotation keeps it and gains a synthesized @display.
        Assert.assertTrue(modifiedSource.contains("@Labelled"),
                "Expected the existing class-level annotation to be preserved");
        Assert.assertTrue(modifiedSource.contains(
                        "@display {label: \"LabelledAgent\", agentMetadata: "
                                + "{tools: [{name: \"someTool\", kind: ai:FUNCTION_TOOL}], "
                                + "systemPrompt: {role: \"Labelled\", instructions: \"Do work.\"}, "
                                + "modelProvider: {parameterName: \"model\"}}}"),
                "Expected a synthesized @display alongside the existing @Labelled annotation");
    }

    // Returns the first generated `agentMetadata: {...}` record (up to its matching closing brace), so negative
    // assertions can be scoped to the metadata rather than the whole document (where a skipped tool's name may
    // still appear in the source).
    private static String agentMetadataAnnotation(String source) {
        int start = source.indexOf("agentMetadata: {tools: [");
        if (start < 0) {
            return "";
        }
        int depth = 0;
        for (int i = source.indexOf('{', start); i < source.length(); i++) {
            char character = source.charAt(i);
            if (character == '{') {
                depth++;
            } else if (character == '}' && --depth == 0) {
                return source.substring(start, i + 1);
            }
        }
        return source.substring(start);
    }

    private static int countOccurrences(String source, String target) {
        int count = 0;
        int index = source.indexOf(target);
        while (index >= 0) {
            count += 1;
            index = source.indexOf(target, index + target.length());
        }
        return count;
    }

    private static String getModifiedSourceForProject(String packagePath) {
        BuildProject project = BuildProject.load(getEnvironmentBuilder(), RESOURCE_DIRECTORY.resolve(packagePath));
        DiagnosticResult diagnosticResult = project.currentPackage().runCodeGenAndModifyPlugins();
        Assert.assertEquals(diagnosticResult.errorCount(), 0,
                "Expected no compilation errors in the " + packagePath + " source: " + diagnosticResult.errors());
        return getModifiedSource(project);
    }

    private static String getModifiedSource(BuildProject project) {
        StringBuilder builder = new StringBuilder();
        Module module = project.currentPackage().getDefaultModule();
        for (DocumentId documentId : module.documentIds()) {
            Document document = module.document(documentId);
            builder.append(document.syntaxTree().toSourceCode());
        }
        return builder.toString();
    }

    private static ProjectEnvironmentBuilder getEnvironmentBuilder() {
        Environment environment = EnvironmentBuilder.getBuilder().setBallerinaHome(DISTRIBUTION_PATH).build();
        return ProjectEnvironmentBuilder.getBuilder(environment);
    }
}
