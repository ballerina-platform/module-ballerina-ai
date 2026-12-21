/*
 * Copyright (c) 2025, WSO2 LLC. (http://www.wso2.com).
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

package io.ballerina.stdlib.ai.plugin;

import io.ballerina.compiler.syntax.tree.AnnotationNode;
import io.ballerina.compiler.syntax.tree.ClassDefinitionNode;
import io.ballerina.compiler.syntax.tree.FunctionDefinitionNode;
import io.ballerina.compiler.syntax.tree.MappingConstructorExpressionNode;
import io.ballerina.compiler.syntax.tree.MappingFieldNode;
import io.ballerina.compiler.syntax.tree.MetadataNode;
import io.ballerina.compiler.syntax.tree.ModuleMemberDeclarationNode;
import io.ballerina.compiler.syntax.tree.ModulePartNode;
import io.ballerina.compiler.syntax.tree.ModuleVariableDeclarationNode;
import io.ballerina.compiler.syntax.tree.Node;
import io.ballerina.compiler.syntax.tree.NodeFactory;
import io.ballerina.compiler.syntax.tree.NodeList;
import io.ballerina.compiler.syntax.tree.NodeParser;
import io.ballerina.compiler.syntax.tree.QualifiedNameReferenceNode;
import io.ballerina.compiler.syntax.tree.SeparatedNodeList;
import io.ballerina.compiler.syntax.tree.SimpleNameReferenceNode;
import io.ballerina.compiler.syntax.tree.SpecificFieldNode;
import io.ballerina.compiler.syntax.tree.SyntaxTree;
import io.ballerina.compiler.syntax.tree.Token;
import io.ballerina.projects.DocumentId;
import io.ballerina.projects.Module;
import io.ballerina.projects.ModuleId;
import io.ballerina.projects.plugins.ModifierTask;
import io.ballerina.projects.plugins.SourceModifierContext;
import io.ballerina.tools.text.TextDocument;

import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.stream.Collectors;
import java.util.stream.Stream;

import static io.ballerina.compiler.syntax.tree.SyntaxKind.AT_TOKEN;
import static io.ballerina.compiler.syntax.tree.SyntaxKind.CLOSE_BRACE_TOKEN;
import static io.ballerina.compiler.syntax.tree.SyntaxKind.COLON_TOKEN;
import static io.ballerina.compiler.syntax.tree.SyntaxKind.COMMA_TOKEN;
import static io.ballerina.compiler.syntax.tree.SyntaxKind.EQUAL_TOKEN;
import static io.ballerina.compiler.syntax.tree.SyntaxKind.OBJECT_METHOD_DEFINITION;
import static io.ballerina.compiler.syntax.tree.SyntaxKind.OPEN_BRACE_TOKEN;
import static io.ballerina.compiler.syntax.tree.SyntaxKind.QUALIFIED_NAME_REFERENCE;
import static io.ballerina.compiler.syntax.tree.SyntaxKind.SEMICOLON_TOKEN;
import static io.ballerina.compiler.syntax.tree.SyntaxKind.SPECIFIC_FIELD;
import static io.ballerina.stdlib.ai.plugin.ToolAnnotationConfig.DESCRIPTION_FIELD_NAME;
import static io.ballerina.stdlib.ai.plugin.ToolAnnotationConfig.NAME_FIELD_NAME;
import static io.ballerina.stdlib.ai.plugin.ToolAnnotationConfig.PARAMETERS_FIELD_NAME;

/**
 * Modifies the AI tool annotations with the generated tool configuration.
 */
class AiSourceModifier implements ModifierTask<SourceModifierContext> {

    private static final String EMPTY_STRING = "";
    private static final int LINE_SEPARATOR = 0x2028;
    private static final int PARAGRAPH_SEPARATOR = 0x2029;
    private static final String DISPLAY_ANNOTATION_NAME = "display";
    private static final String DISPLAY_LABEL_FIELD_NAME = "label";
    private static final String AGENT_METADATA_FIELD_NAME = "agentMetadata";
    private static final String AGENT_METADATA_TOOLS_FIELD_NAME = "tools";
    private static final String AGENT_METADATA_SKILLS_FIELD_NAME = "skills";
    private static final String SKILL_KIND_FIELD_NAME = "kind";
    private static final String SKILL_PATH_FIELD_NAME = "path";
    private static final String SKILL_NAME_FIELD_NAME = "name";
    private static final String AGENT_METADATA_MODEL_PROVIDER_FIELD_NAME = "modelProvider";
    private static final String AGENT_METADATA_MEMORY_FIELD_NAME = "memory";
    private static final String AGENT_METADATA_SYSTEM_PROMPT_FIELD_NAME = "systemPrompt";
    private static final String PARAMETER_NAME_FIELD_NAME = "parameterName";
    private static final String SYSTEM_PROMPT_ROLE_FIELD_NAME = "role";
    private static final String SYSTEM_PROMPT_INSTRUCTIONS_FIELD_NAME = "instructions";
    private static final String TOOL_NAME_FIELD_NAME = "name";
    private static final String TOOL_KIND_FIELD_NAME = "kind";
    private static final String TOOL_LABEL_FIELD_NAME = "label";
    private static final String TOOL_ICON_FIELD_NAME = "icon";
    private final Map<DocumentId, ModifierContext> modifierContextMap;
    private final Set<ModuleId> modulesWithPredefinedInitMethods;
    private final Set<ModuleId> modulesWithDesugaredAgentsWithInitMethod = new HashSet<>();

    AiSourceModifier(Map<DocumentId, ModifierContext> modifierContextMap,
                     Set<ModuleId> modulesWithPredefinedInitMethods) {
        this.modifierContextMap = modifierContextMap;
        this.modulesWithPredefinedInitMethods = modulesWithPredefinedInitMethods;
    }

    @Override
    public void modify(SourceModifierContext context) {
        for (Map.Entry<DocumentId, ModifierContext> entry : modifierContextMap.entrySet()) {
            modifyDocumentWithTools(context, entry.getKey(), entry.getValue());
        }
    }

    private void modifyDocumentWithTools(SourceModifierContext context, DocumentId documentId,
                                         ModifierContext modifierContext) {
        Module module = context.currentPackage().module(documentId.moduleId());
        ModulePartNode rootNode = module.document(documentId).syntaxTree().rootNode();
        ModulePartNode updatedRoot = modifyModulePartRoot(rootNode, modifierContext, documentId);
        updateDocument(context, module, documentId, updatedRoot);
    }

    private ModulePartNode modifyModulePartRoot(ModulePartNode modulePartNode,
                                                ModifierContext modifierContext, DocumentId documentId) {
        List<ModuleMemberDeclarationNode> modifiedMembers = getModifiedModuleMembers(modulePartNode.members(),
                modifierContext, documentId);
        return modulePartNode.modify().withMembers(NodeFactory.createNodeList(modifiedMembers)).apply();
    }

    private List<ModuleMemberDeclarationNode> getModifiedModuleMembers(NodeList<ModuleMemberDeclarationNode> members,
                                                                       ModifierContext modifierContext,
                                                                       DocumentId documentId) {
        Map<AnnotationNode, AnnotationNode> modifiedAnnotations = getModifiedAnnotations(modifierContext);
        Set<ModuleVariableDeclarationNode> agentDeclarations = modifierContext.getModuleLevelAgentDeclarations();
        List<ModuleMemberDeclarationNode> modifiedMembers = new ArrayList<>();

        for (ModuleMemberDeclarationNode member : members) {
            modifiedMembers.add(getModifiedModuleMember(member, modifiedAnnotations, agentDeclarations,
                    modifierContext.getAgentMetadataConfigMap()));
        }
        ModuleId moduleId = documentId.moduleId();
        if (!modulesWithPredefinedInitMethods.contains(moduleId)
                && !modulesWithDesugaredAgentsWithInitMethod.contains(moduleId)) {
            List<ModuleVariableDeclarationNode> moduleLevelAgents = getModuleLevelAgentDeclarations(moduleId);
            if (!moduleLevelAgents.isEmpty()) {
                modulesWithDesugaredAgentsWithInitMethod.add(moduleId);
                modifiedMembers.add(desugarAgentsWithinInitFunction(moduleLevelAgents));
            }
        }
        return modifiedMembers;
    }

    private List<ModuleVariableDeclarationNode> getModuleLevelAgentDeclarations(ModuleId moduleId) {
        Set<DocumentId> documentIds = this.modifierContextMap
                .keySet().stream()
                .filter(doc -> doc.moduleId().equals(moduleId)).collect(Collectors.toSet());
        Stream<ModifierContext> modifierContextStream = this.modifierContextMap.entrySet().stream()
                .filter(entry -> documentIds.contains(entry.getKey())).map(Map.Entry::getValue);
        return modifierContextStream
                .map(ModifierContext::getModuleLevelAgentDeclarations).flatMap(Collection::stream).toList();
    }

    private ModuleMemberDeclarationNode desugarAgentsWithinInitFunction(
            List<ModuleVariableDeclarationNode> agentDeclarations) {
        String agentInitializationSourceCode = agentDeclarations.stream().map(Node::toSourceCode)
                .map(code -> code.replaceFirst(".*:Agent", EMPTY_STRING))
                .collect(Collectors.joining(EMPTY_STRING));
        return NodeParser.parseModuleMemberDeclaration("function init() returns error? {"
                + agentInitializationSourceCode + "}");
    }

    /**
     * Retrieves a map of modified annotations based on the provided modifier context.
     * <p>
     * This method iterates through the annotation configuration map from the given {@link ModifierContext}, applies
     * modifications to each annotation using the {@link #getModifiedAnnotation} method, and returns a new map with the
     * original annotations as keys and the modified annotations as values.
     *
     * @param modifierContext the context containing annotation configurations to be modified
     * @return a map where the keys are the original {@link AnnotationNode} objects and the values are the modified
     * {@link AnnotationNode} objects
     */
    private Map<AnnotationNode, AnnotationNode> getModifiedAnnotations(ModifierContext modifierContext) {
        Map<AnnotationNode, AnnotationNode> updatedAnnotationMap = new HashMap<>();
        for (Map.Entry<AnnotationNode, ToolAnnotationConfig> entry : modifierContext
                .getAnnotationConfigMap().entrySet()) {
            updatedAnnotationMap.put(entry.getKey(), getModifiedAnnotation(entry.getKey(), entry.getValue()));
        }
        return updatedAnnotationMap;
    }

    private AnnotationNode getModifiedAnnotation(AnnotationNode targetNode, ToolAnnotationConfig config) {
        // Handle the following cases separately to preserve line numbers.
        // Otherwise, other compiler errors may have altered line numbers, leading to confusion.
        if (targetNode.annotValue().isEmpty()) {
            // Handle the case where the annotation is empty (e.g., @ai:AgentTool).
            return handleAnnotationWithoutMappingConstructor(targetNode, config);
        }
        // Handle the case where the annotation has existing values (e.g., @ai:AgentTool{...}).
        return handleAnnotationWithMappingConstructor(targetNode, config);
    }

    private AnnotationNode handleAnnotationWithoutMappingConstructor(AnnotationNode targetNode,
                                                                     ToolAnnotationConfig config) {
        String mappingConstructorExpression = generateConfigMappingConstructor(config);
        MappingConstructorExpressionNode mappingConstructorNode = (MappingConstructorExpressionNode) NodeParser
                .parseExpression(mappingConstructorExpression);

        Node annotationReference = targetNode.annotReference();
        if (annotationReference.kind() == QUALIFIED_NAME_REFERENCE) {
            QualifiedNameReferenceNode qualifiedNameReferenceNode = (QualifiedNameReferenceNode) annotationReference;
            String identifier = qualifiedNameReferenceNode.identifier().text().replaceAll("\\R", EMPTY_STRING);
            String modulePrefix = qualifiedNameReferenceNode.modulePrefix().text();
            annotationReference = NodeFactory.createQualifiedNameReferenceNode(
                    NodeFactory.createIdentifierToken(modulePrefix),
                    NodeFactory.createToken(COLON_TOKEN),
                    NodeFactory.createIdentifierToken(identifier)
            );
            Token closeBraceTokenWithNewLine = NodeFactory.createToken(
                    CLOSE_BRACE_TOKEN,
                    NodeFactory.createEmptyMinutiaeList(),
                    NodeFactory.createMinutiaeList(
                            NodeFactory.createEndOfLineMinutiae(System.lineSeparator())));
            mappingConstructorNode = mappingConstructorNode.modify().withCloseBrace(closeBraceTokenWithNewLine).apply();
        }
        return NodeFactory.createAnnotationNode(targetNode.atToken(), annotationReference, mappingConstructorNode);
    }

    private String generateConfigMappingConstructor(ToolAnnotationConfig config) {
        return generateConfigMappingConstructor(config, OPEN_BRACE_TOKEN.stringValue(),
                CLOSE_BRACE_TOKEN.stringValue());
    }

    private String generateConfigMappingConstructor(ToolAnnotationConfig config, String openBraceSource,
                                                    String closeBraceSource) {
        String name = config.name().replaceAll("\\R", " ");
        return openBraceSource + String.format("name:%s,description:%s,parameters:%s",
                name,
                config.description() != null ? config.description().replaceAll("\\R", " ") : name,
                config.parameterSchema()) + closeBraceSource;
    }

    private AnnotationNode handleAnnotationWithMappingConstructor(AnnotationNode targetNode,
                                                                  ToolAnnotationConfig config) {
        MappingConstructorExpressionNode mappingConstructorNode = getMappingConstructorExpressionNode(targetNode);
        Set<String> existingFieldNames = extractFieldNames(mappingConstructorNode.fields());
        List<MappingFieldNode> missingFields = getMissingFields(existingFieldNames, config);

        String missingFieldSourceCode = generateMissingFieldSourceCode(missingFields);
        if (missingFieldSourceCode == null) {
            return targetNode;
        }
        String annotationSourceCode = targetNode.toSourceCode();
        String modifiedAnnotationSourceCode = getModifiedAnnotationSourceCode(annotationSourceCode,
                missingFieldSourceCode);
        return NodeParser.parseAnnotation(modifiedAnnotationSourceCode);
    }

    private Set<String> extractFieldNames(SeparatedNodeList<MappingFieldNode> fields) {
        return fields.stream()
                .filter(field -> field.kind() == SPECIFIC_FIELD)
                .map(field -> (SpecificFieldNode) field)
                .map(specificFieldNode -> specificFieldNode.fieldName().toSourceCode().trim())
                .collect(Collectors.toSet());
    }

    private String generateMissingFieldSourceCode(List<MappingFieldNode> missingFields) {
        return missingFields.isEmpty() ? null :
                missingFields.stream()
                        .map(Node::toSourceCode)
                        .collect(Collectors.joining(COMMA_TOKEN.stringValue()));
    }

    private static String getModifiedAnnotationSourceCode(String annotationSourceCode,
                                                          String missingFieldSourceCode) {
        int closeBraceTokenIndex = annotationSourceCode.lastIndexOf(CLOSE_BRACE_TOKEN.stringValue());
        String sourceBeforeCloseBrace = annotationSourceCode.substring(0, closeBraceTokenIndex);
        String sourceAfterCloseBrace = annotationSourceCode.substring(closeBraceTokenIndex);

        String endsWithBracesRegex = ".*\\{\\s*$";
        if (sourceBeforeCloseBrace.matches(endsWithBracesRegex)) {
            return sourceBeforeCloseBrace + missingFieldSourceCode + sourceAfterCloseBrace;
        }
        return sourceBeforeCloseBrace + COMMA_TOKEN.stringValue() + missingFieldSourceCode + sourceAfterCloseBrace;
    }

    private MappingConstructorExpressionNode getMappingConstructorExpressionNode(AnnotationNode targetNode) {
        @SuppressWarnings("OptionalGetWithoutIsPresent")
        MappingConstructorExpressionNode mappingConstructorExpressionNode = targetNode.annotValue().get();
        return mappingConstructorExpressionNode;
    }

    private List<MappingFieldNode> getMissingFields(Set<String> existingFieldNames, ToolAnnotationConfig config) {
        List<String> requiredFields = List.of(NAME_FIELD_NAME, DESCRIPTION_FIELD_NAME, PARAMETERS_FIELD_NAME);
        List<MappingFieldNode> missingFields = new ArrayList<>();
        for (String fieldName : requiredFields) {
            if (!existingFieldNames.contains(fieldName)) {
                missingFields.add(NodeFactory.createSpecificFieldNode(
                        null,
                        NodeFactory.createIdentifierToken(fieldName),
                        NodeFactory.createToken(COLON_TOKEN),
                        NodeParser.parseExpression(config.get(fieldName))
                ));
            }
        }
        return missingFields;
    }

    private ModuleMemberDeclarationNode getModifiedModuleMember(ModuleMemberDeclarationNode member,
                                                                Map<AnnotationNode, AnnotationNode> modifiedAnnotations,
                                                                Set<ModuleVariableDeclarationNode> agentDeclarations,
                                                                Map<ClassDefinitionNode, AgentMetadataConfig>
                                                                        agentMetadataConfigMap) {
        return switch (member.kind()) {
            case FUNCTION_DEFINITION -> modifyFunction((FunctionDefinitionNode) member, modifiedAnnotations);
            case MODULE_VAR_DECL -> modifyVariableDeclaration((ModuleVariableDeclarationNode) member,
                    agentDeclarations);
            case CLASS_DEFINITION -> modifyClassDefinition((ClassDefinitionNode) member, modifiedAnnotations,
                    agentMetadataConfigMap.get(member));
            default -> member;
        };
    }

    private ModuleMemberDeclarationNode modifyClassDefinition(ClassDefinitionNode classDefinitionNode,
                                                              Map<AnnotationNode, AnnotationNode> modifiedAnnotations,
                                                              AgentMetadataConfig agentMetadataConfig) {
        NodeList<Node> members = classDefinitionNode.members();
        ArrayList<Node> modifiedMembers = new ArrayList<>();

        for (Node member : members) {
            if (member.kind() == OBJECT_METHOD_DEFINITION) {
                FunctionDefinitionNode methodDeclarationNode = (FunctionDefinitionNode) member;
                if (methodDeclarationNode.metadata().isPresent()) {
                    MetadataNode modifiedMetadata = modifyMetadata(methodDeclarationNode.metadata().get(),
                            modifiedAnnotations);
                    methodDeclarationNode = methodDeclarationNode.modify().withMetadata(modifiedMetadata).apply();
                }
                modifiedMembers.add(methodDeclarationNode);
            } else {
                modifiedMembers.add(member);
            }
        }
        ClassDefinitionNode modifiedClass = classDefinitionNode.modify()
                .withMembers(NodeFactory.createNodeList(modifiedMembers)).apply();
        if (agentMetadataConfig == null) {
            return modifiedClass;
        }
        return attachAgentMetadataAnnotation(modifiedClass, agentMetadataConfig);
    }

    /**
     * Records the generated agent metadata in the `agentMetadata` field of the custom agent class's `@display`
     * annotation, so consumers of a shared agent can discover its composition. If the class already has a `@display`,
     * the field is merged into it (preserving its existing fields); otherwise a `@display` is synthesized with a
     * `label` defaulting to the class name. A `@display` that already carries an `agentMetadata` field (user-written)
     * is left untouched. The annotation is written inline (without newlines) to preserve the original line numbers.
     */
    private ClassDefinitionNode attachAgentMetadataAnnotation(ClassDefinitionNode classDefinitionNode,
                                                              AgentMetadataConfig config) {
        MetadataNode metadataNode = classDefinitionNode.metadata().orElseGet(() ->
                NodeFactory.createMetadataNode(null, NodeFactory.createEmptyNodeList()));
        List<AnnotationNode> updatedAnnotations = new ArrayList<>();
        boolean displayFound = false;
        for (AnnotationNode annotation : metadataNode.annotations()) {
            if (isDisplayAnnotation(annotation)) {
                displayFound = true;
                if (hasAgentMetadataField(annotation)) {
                    return classDefinitionNode;
                }
                updatedAnnotations.add(mergeAgentMetadataIntoDisplay(annotation, config));
            } else {
                updatedAnnotations.add(annotation);
            }
        }
        if (!displayFound) {
            updatedAnnotations.add(createDisplayAnnotation(classDefinitionNode.className().text(), config));
        }
        MetadataNode updatedMetadata = metadataNode.modify()
                .withAnnotations(NodeFactory.createNodeList(updatedAnnotations)).apply();
        return classDefinitionNode.modify().withMetadata(updatedMetadata).apply();
    }

    private boolean isDisplayAnnotation(AnnotationNode annotationNode) {
        return annotationNode.annotReference() instanceof SimpleNameReferenceNode referenceNode
                && DISPLAY_ANNOTATION_NAME.equals(referenceNode.name().text());
    }

    private boolean hasAgentMetadataField(AnnotationNode displayAnnotation) {
        return displayAnnotation.annotValue()
                .map(mapping -> mapping.fields().stream().anyMatch(field -> field instanceof SpecificFieldNode specific
                        && AGENT_METADATA_FIELD_NAME.equals(specific.fieldName().toSourceCode().trim())))
                .orElse(false);
    }

    private AnnotationNode mergeAgentMetadataIntoDisplay(AnnotationNode displayAnnotation, AgentMetadataConfig config) {
        List<String> fieldSources = new ArrayList<>();
        displayAnnotation.annotValue().ifPresent(mapping -> mapping.fields()
                .forEach(field -> fieldSources.add(field.toSourceCode().trim())));
        fieldSources.add(agentMetadataFieldSource(config));
        return parseDisplayAnnotation(fieldSources);
    }

    private AnnotationNode createDisplayAnnotation(String className, AgentMetadataConfig config) {
        List<String> fieldSources = new ArrayList<>();
        fieldSources.add(DISPLAY_LABEL_FIELD_NAME + COLON_TOKEN.stringValue() + " " + toStringLiteral(className));
        fieldSources.add(agentMetadataFieldSource(config));
        return parseDisplayAnnotation(fieldSources);
    }

    private String agentMetadataFieldSource(AgentMetadataConfig config) {
        return AGENT_METADATA_FIELD_NAME + COLON_TOKEN.stringValue() + " " + agentMetadataRecordSource(config);
    }

    private AnnotationNode parseDisplayAnnotation(List<String> fieldSources) {
        String annotationSource = AT_TOKEN.stringValue() + DISPLAY_ANNOTATION_NAME + " "
                + OPEN_BRACE_TOKEN.stringValue() + String.join(COMMA_TOKEN.stringValue() + " ", fieldSources)
                + CLOSE_BRACE_TOKEN.stringValue() + " ";
        return NodeParser.parseAnnotation(annotationSource);
    }

    // Renders the `ai:AgentMetadataConfig` record literal, e.g. {@code {tools: [...], skills: [...]}}.
    private String agentMetadataRecordSource(AgentMetadataConfig config) {
        String tools = config.tools().stream().map(tool -> toolMetadataSource(tool, config.aiModulePrefix()))
                .collect(Collectors.joining(COMMA_TOKEN.stringValue() + " ", "[", "]"));
        StringBuilder record = new StringBuilder(OPEN_BRACE_TOKEN.stringValue())
                .append(AGENT_METADATA_TOOLS_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ").append(tools);
        if (!config.skills().isEmpty()) {
            String skills = config.skills().stream().map(skill -> skillMetadataSource(skill, config.aiModulePrefix()))
                    .collect(Collectors.joining(COMMA_TOKEN.stringValue() + " ", "[", "]"));
            record.append(COMMA_TOKEN.stringValue()).append(" ")
                    .append(AGENT_METADATA_SKILLS_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                    .append(skills);
        }
        if (config.systemPrompt() != null) {
            record.append(COMMA_TOKEN.stringValue()).append(" ")
                    .append(AGENT_METADATA_SYSTEM_PROMPT_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                    .append(systemPromptSource(config.systemPrompt()));
        }
        if (config.modelProviderParamName() != null) {
            record.append(COMMA_TOKEN.stringValue()).append(" ")
                    .append(AGENT_METADATA_MODEL_PROVIDER_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                    .append(parameterInfoSource(config.modelProviderParamName()));
        }
        if (config.memoryParamName() != null) {
            record.append(COMMA_TOKEN.stringValue()).append(" ")
                    .append(AGENT_METADATA_MEMORY_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                    .append(parameterInfoSource(config.memoryParamName()));
        }
        return record.append(CLOSE_BRACE_TOKEN.stringValue()).toString();
    }

    // Renders an `ai:ParameterInfo` record literal, e.g. {@code {parameterName: "model"}}.
    private String parameterInfoSource(String parameterName) {
        return OPEN_BRACE_TOKEN.stringValue() + PARAMETER_NAME_FIELD_NAME + COLON_TOKEN.stringValue() + " "
                + toStringLiteral(parameterName) + CLOSE_BRACE_TOKEN.stringValue();
    }

    // Renders an `ai:SystemPrompt` record literal, e.g. {@code {role: "Tutor", instructions: "Help."}}.
    private String systemPromptSource(SystemPromptMetadata systemPrompt) {
        return OPEN_BRACE_TOKEN.stringValue() + SYSTEM_PROMPT_ROLE_FIELD_NAME + COLON_TOKEN.stringValue() + " "
                + toStringLiteral(systemPrompt.role()) + COMMA_TOKEN.stringValue() + " "
                + SYSTEM_PROMPT_INSTRUCTIONS_FIELD_NAME + COLON_TOKEN.stringValue() + " "
                + toStringLiteral(systemPrompt.instructions()) + CLOSE_BRACE_TOKEN.stringValue();
    }

    /**
     * Renders a single tool as a `ToolMetadata` record literal, e.g.
     * {@code {name: "search", kind: ai:FUNCTION, label: "Search"}}. The `kind` is referenced as an `ai:`-qualified enum
     * member (a constant expression) and optional `label`/`icon` fields are emitted only when present, so the result
     * stays a single-line constant expression.
     */
    private String toolMetadataSource(ToolMetadata tool, String aiModulePrefix) {
        StringBuilder builder = new StringBuilder(OPEN_BRACE_TOKEN.stringValue());
        builder.append(TOOL_NAME_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                .append(toStringLiteral(tool.name()));
        builder.append(COMMA_TOKEN.stringValue()).append(" ")
                .append(TOOL_KIND_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                .append(aiModulePrefix).append(COLON_TOKEN.stringValue()).append(tool.kind().name());
        if (tool.label() != null) {
            builder.append(COMMA_TOKEN.stringValue()).append(" ")
                    .append(TOOL_LABEL_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                    .append(toStringLiteral(tool.label()));
        }
        if (tool.icon() != null) {
            builder.append(COMMA_TOKEN.stringValue()).append(" ")
                    .append(TOOL_ICON_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                    .append(toStringLiteral(tool.icon()));
        }
        return builder.append(CLOSE_BRACE_TOKEN.stringValue()).toString();
    }

    /**
     * Renders a single skill entry as a `SkillMetadata` record literal, e.g.
     * {@code {kind: ai:LOCAL_SKILL_SOURCE, path: "./skills"}} or {@code {kind: ai:INLINE_SKILL, name: "tone"}}.
     */
    private String skillMetadataSource(SkillMetadata skill, String aiModulePrefix) {
        StringBuilder builder = new StringBuilder(OPEN_BRACE_TOKEN.stringValue());
        builder.append(SKILL_KIND_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                .append(aiModulePrefix).append(COLON_TOKEN.stringValue()).append(skill.kind().name());
        if (skill.path() != null) {
            builder.append(COMMA_TOKEN.stringValue()).append(" ")
                    .append(SKILL_PATH_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                    .append(toStringLiteral(skill.path()));
        }
        if (skill.name() != null) {
            builder.append(COMMA_TOKEN.stringValue()).append(" ")
                    .append(SKILL_NAME_FIELD_NAME).append(COLON_TOKEN.stringValue()).append(" ")
                    .append(toStringLiteral(skill.name()));
        }
        return builder.append(CLOSE_BRACE_TOKEN.stringValue()).toString();
    }

    /**
     * Returns a string literal whose value is {@code value}. Line breaks and other control characters are escaped,
     * not replaced, so the value is kept and the generated annotation stays on one line.
     */
    private String toStringLiteral(String value) {
        StringBuilder literal = new StringBuilder("\"");
        value.codePoints().forEach(codePoint -> {
            switch (codePoint) {
                case '\\' -> literal.append("\\\\");
                case '"' -> literal.append("\\\"");
                case '\n' -> literal.append("\\n");
                case '\r' -> literal.append("\\r");
                case '\t' -> literal.append("\\t");
                default -> {
                    if (Character.isISOControl(codePoint) || codePoint == LINE_SEPARATOR
                            || codePoint == PARAGRAPH_SEPARATOR) {
                        literal.append("\\u{").append(Integer.toHexString(codePoint)).append('}');
                    } else {
                        literal.appendCodePoint(codePoint);
                    }
                }
            }
        });
        return literal.append('"').toString();
    }

    private ModuleMemberDeclarationNode modifyVariableDeclaration(
            ModuleVariableDeclarationNode member, Set<ModuleVariableDeclarationNode> agentDeclarations) {
        if (!agentDeclarations.contains(member)) {
            return member;
        }
        String sourceCode = member.toSourceCode();
        int numberOfNewLines = sourceCode.length() - sourceCode.replaceAll("\\R", EMPTY_STRING).length();
        sourceCode = sourceCode.replace(member.leadingMinutiae().toString(), EMPTY_STRING);
        String modifiedSource = sourceCode.split(EQUAL_TOKEN.stringValue())[0].trim() + SEMICOLON_TOKEN.stringValue()
                + System.lineSeparator().repeat(numberOfNewLines);
        return NodeParser.parseModuleMemberDeclaration(modifiedSource);
    }

    private FunctionDefinitionNode modifyFunction(FunctionDefinitionNode functionNode,
                                                  Map<AnnotationNode, AnnotationNode> modifiedAnnotations) {
        if (functionNode.metadata().isEmpty()) {
            return functionNode;
        }
        MetadataNode modifiedMetadata = modifyMetadata(functionNode.metadata().get(), modifiedAnnotations);
        return functionNode.modify().withMetadata(modifiedMetadata).apply();
    }

    private MetadataNode modifyMetadata(MetadataNode metadata,
                                        Map<AnnotationNode, AnnotationNode> modifiedAnnotations) {
        List<AnnotationNode> updatedAnnotations = new ArrayList<>();
        for (AnnotationNode annotation : metadata.annotations()) {
            updatedAnnotations.add(modifiedAnnotations.getOrDefault(annotation, annotation));
        }
        return metadata.modify().withAnnotations(NodeFactory.createNodeList(updatedAnnotations)).apply();
    }

    private void updateDocument(SourceModifierContext context, Module module, DocumentId documentId,
                                ModulePartNode updatedRoot) {
        SyntaxTree syntaxTree = module.document(documentId).syntaxTree().modifyWith(updatedRoot);
        TextDocument textDocument = syntaxTree.textDocument();
        if (module.documentIds().contains(documentId)) {
            context.modifySourceFile(textDocument, documentId);
        } else {
            context.modifyTestSourceFile(textDocument, documentId);
        }
    }
}
