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

import ai.observe;

import ballerina/cache;
import ballerina/jballerina.java;
import ballerina/log;
import ballerina/time;
import ballerina/uuid;

const INFER_TOOL_COUNT = "INFER_TOOL_COUNT";
const DEFAULT_MINIMUM_MAX_ITERATIONS = 10;
const STRUCTURED_OUTPUT_TOOL = "__ballerina_ai_structured_result__";

# Represents the system prompt given to the agent.
@display {label: "System Prompt"}
public type SystemPrompt record {|

    # The role or responsibility assigned to the agent
    @display {label: "Role"}
    string role;

    # Specific instructions for the agent
    @display {label: "Instructions"}
    string instructions;
|};

# Represents the authentication credentials of an autonomous agent.
@display {label: "Agent Credential"}
public type Credential record {|

    # The unique identifier assigned to the agent.
    @display {label: "Agent ID"}
    string id;

    # The secret associated with the agent.
    @display {label: "Agent Secret"}
    string secret;
|};

# Provides a set of configurations for the agent.
@display {label: "Agent Configuration"}
public type AgentConfiguration record {|

    # The system prompt assigned to the agent
    @display {label: "System Prompt"}
    SystemPrompt systemPrompt;

    # The model used by the agent
    @display {label: "Model"}
    ModelProvider model;

    # The tools available for the agent
    @display {label: "Tools"}
    (BaseToolKit|ToolConfig|FunctionTool)[] tools = [];

    # Skills available to the agent. Only each skill's name and description are added to the system prompt;
    # the full instructions and resources are loaded on demand through built-in skill tools.
    @display {label: "Skills"}
    SkillSource[] skills?;

    # The maximum number of reasoning-action cycles the agent performs to complete the task.
    # A single cycle is one LLM call plus the execution of every tool call returned in
    # that response, so multiple tool calls from one response count as one iteration.
    # Defaults to `max(number of tools, 10)` — i.e., at least 10, or more if the
    # agent has more tools available.
    @display {label: "Maximum Iterations"}
    INFER_TOOL_COUNT|int maxIter = INFER_TOOL_COUNT;

    # Specifies whether verbose logging is enabled
    @display {label: "Verbose"}
    boolean verbose = false;

    # The memory used by the agent to store and manage conversation history.
    # Defaults to use an in-memory message store that trims on overflow, if unspecified.
    @display {label: "Memory"}
    Memory? memory?;

    # Defines the strategies for loading tool schemas into an Agent.
    # By default, all tools are loaded without any filtering.
    @display {label: "Tool Loading Strategy"}
    ToolLoadingStrategy toolLoadingStrategy = NO_FILTER;

    # Specifies whether multiple tool calls returned in a single LLM response are executed in parallel.
    # If `true`, all tool calls from one LLM response are executed concurrently;
    # otherwise, they are executed sequentially, one after another.
    @display {label: "Execute Tool Calls in Parallel"}
    boolean executeToolCallsInParallel = true;

    # Optional authentication details of the agent.
    @display {label: "Agent Credential"}
    Credential credential?;
|};

# Represents the supported agent type abstractions: an agent whose return type is inferred from the call
# site, or one that fixes its return type to a specific `anydata` value.
public type AgentType DependentlyTypedAgent|FixedTypedAgent;

# Represents the kind of a tool entry available to an agent.
public enum ToolKind {
    # A function or method tool
    FUNCTION_TOOL,
    # An MCP toolkit; its individual tools are resolved from the MCP server at runtime
    MCP_TOOLKIT,
    # Any other toolkit (e.g., an HTTP toolkit); its tools are resolved at runtime
    TOOLKIT
}

# Provides metadata about a single tool (or toolkit) available to a custom agent.
public type ToolMetadata record {|
    # The tool name. For toolkit entries this is the variable name used in the agent (or the
    # toolkit's type name when the toolkit is constructed inline).
    string name;
    # The kind of tool entry
    ToolKind kind;
    # The UI label from the tool's `@display` annotation, if present
    string label?;
    # The icon path from the tool's `@display` annotation, if present
    string icon?;
|};

# Represents the kind of a skill entry available to an agent.
public enum SkillKind {
    # A skill directory, or a directory of skills, on the local file system
    LOCAL_SKILL_SOURCE,
    # A skill directory, or a directory of skills, packaged in the `resources` directory of a package
    PACKAGED_SKILL_SOURCE,
    # A skill defined inline in code
    INLINE_SKILL
}

# Provides metadata about a single skill entry available to a custom agent.
public type SkillMetadata record {|
    # The kind of skill entry
    SkillKind kind;
    # The path of a local skill source, or the resource path of a packaged skill source, when it is written as a
    # literal
    string path?;
    # The name of an inline skill when it is written as a literal, or otherwise the variable name used in the
    # agent for the skill entry
    string name?;
|};

# Identifies an `init` parameter of a custom agent definition through which a dependency is supplied.
public type ParameterInfo record {|
    # The name of the parameter in the `init` method's signature
    string parameterName;
|};

# Provides metadata about a custom agent definition.
# A compiler plugin records this for each custom agent (a class implementing `ai:AgentType`) within the
# `agentMetadata` field of the class's `@display` annotation, so consumers of a shared agent definition can
# discover its composition without access to the implementation. The recorded value lists the tools that are
# statically identifiable from the `ai:Agent` constructed in the class's `init` method, the agent's system
# prompt when resolvable, and the `init` parameters that supply the model provider and memory, if any.
public type AgentMetadataConfig record {|
    # The tools available to the agent
    ToolMetadata[] tools = [];
    # The skills available to the agent
    SkillMetadata[] skills = [];
    # The system prompt of the composed agent. Present only when both the role and the instructions are
    # statically resolvable (string literals, interpolation-free string templates, or `const` references).
    SystemPrompt systemPrompt?;
    # The `init` parameter through which the agent's model provider is supplied.
    # Absent when the model is not injectable via the constructor (e.g., it is created internally).
    ParameterInfo modelProvider?;
    # The `init` parameter through which the agent's memory is supplied.
    # Absent when the memory is not injectable via the constructor.
    ParameterInfo memory?;
|};

# Represents an agent whose `run` return type is inferred from the expected type at the call site.
# Callers decide whether they want the full `Trace`, the raw `string` answer, or the answer bound 
# to a structured `anydata` type.
public type DependentlyTypedAgent distinct isolated object {
    # Executes the agent for the given query and binds the result to the inferred return type.
    #
    # Pass a `anydata`/`Prompt` to start a new turn, or a `Resume` (the human's decisions on a
    # previously paused run) to continue a run that paused for human approval. The input type is
    # what distinguishes the two - there is no separate resume operation.
    #
    # Set `enableStreaming` to `true` and bind the result to `stream<string, Error?>` (the answer text) or
    # `stream<AgentEvent, Error?>` (every step of the run) to receive the response as it is generated.
    #
    # + query - A query to start a new turn (`anydata`/`Prompt`), or a `Resume` to continue a paused run
    # + sessionId - The ID associated with the agent memory
    # + context - The additional context that can be used during agent tool execution
    # + td - Type descriptor specifying the expected return type format
    # + enableStreaming - Whether to stream the response; requires `td` to be one of the supported stream types
    # + return - The agent's response bound to `td`, or an `Error`
    public isolated function run(@display {label: "Query"} anydata|Prompt|Resume query,
            @display {label: "Session ID"} string sessionId = DEFAULT_SESSION_ID,
            Context context = new,
            typedesc<Trace|anydata|stream<string, Error?>|stream<AgentEvent, Error?>> td = <>,
            @display {label: "Enable Streaming"} boolean enableStreaming = false) returns td|Error;
};

# Represents a reusable agent definition with a fixed `anydata` return type. Implementations typically
# compose an `Agent` and delegate to it, exposing a domain-specific return type from `run` while still
# surfacing the full execution `Trace` via `trace`.
public type FixedTypedAgent distinct isolated object {
    # Executes the agent for the given query and returns the result bound to the implementation's fixed type.
    #
    # + query - The query to be executed by the agent, as a plain string or a `Prompt` template
    # + sessionId - The ID associated with the agent memory
    # + context - The additional context that can be used during agent tool execution
    # + return - The agent's response as an `anydata` value, or an `Error`
    public isolated function run(@display {label: "Query"} string|Prompt query,
            @display {label: "Session ID"} string sessionId = DEFAULT_SESSION_ID,
            Context context = new) returns anydata|Error;

    # Executes the agent for the given query and returns the full execution trace.
    #
    # + query - The query to be executed by the agent, as a plain string or a `Prompt` template
    # + sessionId - The ID associated with the agent memory
    # + context - The additional context that can be used during agent tool execution
    # + return - The execution `Trace`, or an `Error`
    public isolated function trace(@display {label: "Query"} string|Prompt query,
            @display {label: "Session ID"} string sessionId = DEFAULT_SESSION_ID,
            Context context = new) returns Trace|Error;
};

# Represents an agent.
public isolated distinct class Agent {
    *DependentlyTypedAgent;

    # Tool store to be used by the agent
    final ToolStore toolStore;
    # LLM model instance (should be a function call model)
    final ModelProvider model;
    # The memory associated with the agent.
    final Memory memory;
    # Represents if the agent is stateless or not.
    final boolean stateless;
    # Strategy used to control how and when tools are loaded for the agent.
    final ToolLoadingStrategy toolLoadingStrategy;
    # Cache used to store and reuse authentication tokens for tool access.
    final cache:Cache tokenManager = new ();
    # Authentication configuration used for acquiring OAuth tokens when accessing secured tools.
    final readonly & Credential? agentCredential;
    # Persists HITL pause checkpoints. The configured `memory` itself when it is a
    # `ShortTermMemory` (which persists checkpoints in its store), otherwise a private in-memory
    # `ShortTermMemory` fallback that is not durable across a restart or a run on another replica.
    final ShortTermMemory checkpointer;
    # Approval rule for every tool that requires human approval before execution, keyed by tool
    # name. A rule comes from the tool's own declaration - the `@ai:AgentTool {requiresApproval}`
    # annotation or `ToolConfig.requiresApproval`.
    final readonly & map<RequiresApproval> approvalRules;
    # Indicates whether multiple tool calls from a single LLM response are executed in parallel.
    final boolean executeToolCallsInParallel;
    // Whether any tool can gate a call on human approval, and so whether this agent can ever pause.
    // Fixed at init from the readonly tool store, so it is a lifetime-stable property of the agent.
    // A tool declaring `requiresApproval: false` does not count; a function-valued rule does, since
    // only the proposed arguments decide whether it gates.
    private final boolean hitlEnabled;
    private final int maxIter;
    private final readonly & SystemPrompt systemPrompt;
    // The catalog of the configured skills added to the system prompt, or `()` when there are no skills.
    private final string? skillCatalog;
    private final boolean verbose;
    private final string uniqueId = uuid:createRandomUuid();
    private final readonly & ToolSchema[] toolSchemas;
    private string? agentId = ();

    # Initialize an Agent.
    #
    # + config - Configuration used to initialize an agent
    public isolated function init(@display {label: "Agent Configuration"} *AgentConfiguration config) returns Error? {
        observe:CreateAgentSpan span = observe:createCreateAgentSpan(config.systemPrompt.role);
        span.addId(self.uniqueId);

        INFER_TOOL_COUNT|int maxIter = config.maxIter;
        self.verbose = config.verbose;
        self.systemPrompt = config.systemPrompt.cloneReadOnly();
        Memory? memory = config.hasKey("memory") ? config?.memory : check new ShortTermMemory();
        observe:CreateAgentIdentitySpan? agentIdentitySpan = ();
        Credential? agentCredential = config.credential;
        if agentCredential is Credential {
            agentIdentitySpan = observe:createCreateAgentIdentitySpan(config.systemPrompt.role);
            self.agentId = agentCredential.id.cloneReadOnly();
            if agentIdentitySpan is observe:CreateAgentIdentitySpan {
                agentIdentitySpan.addId(agentCredential.id);
            }
        }
        do {
            map<SkillInfo> & readonly skills = check loadSkills(config.skills ?: []);
            if skills.length() == 0 {
                self.skillCatalog = ();
                self.toolStore = check new (...config.tools);
            } else {
                self.skillCatalog = buildSkillCatalog(skills);
                self.toolStore = check new (...[...config.tools, new SkillsToolKit(skills)]);
                span.addSkills(skills.keys());
            }
            span.addSystemInstructions(getFomatedSystemPrompt(config.systemPrompt, self.skillCatalog));
            self.model = config.model;
            self.memory = memory ?: check new ShortTermMemory();
            self.stateless = memory is ();
            self.toolLoadingStrategy = config.toolLoadingStrategy;
            self.executeToolCallsInParallel = config.executeToolCallsInParallel;
            self.agentCredential = agentCredential.cloneReadOnly();
            self.toolSchemas = self.toolStore.getToolSchema().cloneReadOnly();
            self.maxIter = maxIter is INFER_TOOL_COUNT ?
                int:max(self.toolSchemas.length(), DEFAULT_MINIMUM_MAX_ITERATIONS) : maxIter;
            map<RequiresApproval> approvalRules = {};
            foreach Tool tool in self.toolStore.tools {
                // `true` gates every call, and a function gates the calls it evaluates to `true`
                // for, so both can pause. `false` cannot, and is the only value left out - the map
                // therefore holds real gates only.
                if tool.requiresApproval !is false {
                    approvalRules[tool.name] = tool.requiresApproval;
                }
            }
            self.approvalRules = approvalRules.cloneReadOnly();
            self.hitlEnabled = approvalRules.length() > 0;
            // The HITL pause checkpoint is persisted through `memory` when it is a
            // `ShortTermMemory` (which persists checkpoints in its configured store), so a single
            // configured store serves both the conversation history and the pause state.
            // Otherwise fall back to a private in-memory `ShortTermMemory`, warning if any tool can
            // actually gate, since pauses then won't survive a restart or a run on another replica.
            Memory agentMemory = self.memory;
            if agentMemory is ShortTermMemory {
                self.checkpointer = agentMemory;
            } else {
                self.checkpointer = check new ShortTermMemory();
                if self.hitlEnabled {
                    log:printWarn("The configured memory does not support durable checkpointing; " +
                        "human-in-the-loop pauses will not survive a restart or run on another " +
                        "replica. Use `ShortTermMemory` for durable human-in-the-loop.");
                }
            }
            span.addTools(self.toolStore.getToolsInfo());
            if agentIdentitySpan is observe:CreateAgentIdentitySpan {
                agentIdentitySpan.close();
            }
            span.close();
        } on fail Error err {
            if agentIdentitySpan is observe:CreateAgentIdentitySpan {
                agentIdentitySpan.close(err);
            }
            span.close(err);
            return err;
        }
    }

    # Use LLM to decide the next tool/step(s) based on the function calling APIs.
    #
    # + progress - Execution progress with the current query and execution history
    # + sessionId - The ID associated with the agent memory
    # + return - LLM response containing the tool calls or chat response (or an error if the call fails)
    isolated function selectNextTools(ExecutionProgress progress, string sessionId = DEFAULT_SESSION_ID)
            returns FunctionCall[]|string|Error {
        var [messages, tools] = check self.prepareToolSelection(progress, sessionId);
        ChatAssistantMessage response = check self.model->chat(messages, tools);
        return self.interpretToolSelection(response, progress, sessionId);
    }

    # Streaming counterpart of `selectNextTools`: starts the LLM call that decides the next
    # tool/step(s) and returns its chunk stream. A streamed run has no response schema (structured output
    # is not supported when streaming), so the structured-output tool is not offered.
    #
    # + progress - Execution progress with the current query and execution history
    # + sessionId - The ID associated with the agent memory
    # + return - The model's chunk stream, or an error if the request could not be started
    isolated function selectNextToolsAsStream(ExecutionProgress progress, string sessionId = DEFAULT_SESSION_ID)
            returns stream<ChatMessageChunk, Error?>|Error {
        var [messages, tools] = check self.prepareToolSelection(progress, sessionId);
        return self.model->chatAsStream(messages, tools);
    }

    # Builds the messages and the tool definitions for the LLM call that decides the next step(s).
    #
    # + progress - Execution progress with the current query and execution history
    # + sessionId - The ID associated with the agent memory
    # + return - The messages and the tools to send to the LLM, or an error
    isolated function prepareToolSelection(ExecutionProgress progress, string sessionId)
            returns [ChatMessage[], ChatCompletionFunctions[]]|Error {
        ChatMessage[] messages = check createFunctionCallMessages(progress);
        messages.unshift(...progress.history);
        ToolLoadingStrategy toolLoadingStrategy = self.toolLoadingStrategy;
        ChatMessage lastMessage = messages[messages.length() - 1];
        ChatCompletionFunctions[] registeredTools = from Tool tool in self.toolStore.tools.toArray()
            select {
                name: tool.name,
                description: tool.description,
                parameters: tool.variables
            };
        ChatCompletionFunctions[] filteredTools = registeredTools;
        if toolLoadingStrategy == LLM_FILTER && lastMessage is ChatUserMessage {
            ChatCompletionFunctions[]? selectedTools = lazyLoadTools(cloneMessages(messages), registeredTools, self.model);
            if selectedTools !is () {
                filteredTools = selectedTools;
            }
        }

        ResponseSchema? responseSchema = progress.responseSchema;
        if responseSchema is ResponseSchema {
            filteredTools.push(getStructuredOutputTool(responseSchema.schema));
        }

        log:printDebug("Requesting tool selection from LLM",
                executionId = progress.executionId,
                sessionId = sessionId,
                messages = messages.toString(),
                availableTools = filteredTools.toString()
        );
        return [messages, filteredTools];
    }

    # Interprets the LLM's response to a tool selection request as the next step.
    #
    # + response - The LLM's response, whether received whole or assembled from a stream
    # + progress - Execution progress with the current query and execution history
    # + sessionId - The ID associated with the agent memory
    # + return - The tool calls to execute, the final chat response, or an error if neither can be parsed
    isolated function interpretToolSelection(ChatAssistantMessage response, ExecutionProgress progress,
            string sessionId) returns FunctionCall[]|string|Error {
        ResponseSchema? responseSchema = progress.responseSchema;
        FunctionCall[]? toolCalls = getToolCalls(response);
        if toolCalls is FunctionCall[] {
            if responseSchema is ResponseSchema {
                foreach FunctionCall toolCall in toolCalls {
                    if toolCall.name == STRUCTURED_OUTPUT_TOOL {
                        log:printDebug("LLM returned the final answer via the structured-output tool",
                                executionId = progress.executionId,
                                sessionId = sessionId,
                                toolArguments = toolCall.arguments
                        );
                        return getStructuredAnswer(toolCall, responseSchema);
                    }
                }
            }
            log:printDebug("LLM selected tool(s)",
                    executionId = progress.executionId,
                    sessionId = sessionId,
                    toolNames = from FunctionCall toolCall in toolCalls select toolCall.name,
                    toolArguments = from FunctionCall toolCall in toolCalls select toolCall.arguments
            );
            return toolCalls;
        }

        log:printDebug("LLM provided chat response instead of tool call",
                executionId = progress.executionId,
                sessionId = sessionId,
                response = response?.content
        );
        string? content = response?.content;
        if content is string {
            return content;
        }
        log:printDebug("Failed to parse LLM response as valid tool or chat",
                agentId = self.agentId,
                executionId = progress.executionId,
                sessionId = sessionId
        );
        return error LlmInvalidGenerationError("Failed to parse the LLM response into a function call or chat message.",
            llmResponse = content);
    }

    # Executes the agent for a given query.
    #
    # Pass a `anydata`/`Prompt` to start a new turn, or a `Resume` (the human's decisions on a
    # previously paused run) to continue a run that paused for human approval on this session. The
    # input type is what distinguishes a fresh turn from a resume - there is no separate resume
    # operation. A `Resume` for a session with no pending approval fails with `ApprovalNotFoundError`.
    #
    # Set `enableStreaming` to `true` to receive the response as it is generated, binding the result to one of:
    # - `stream<string, Error?>` - the answer text, fragment by fragment. Tool calls run silently; if the
    #   run pauses for human approval, the stream ends with an `ApprovalRequiredError`.
    # - `stream<AgentEvent, Error?>` - every step of the run: `ContentDeltaEvent`/`ReasoningDeltaEvent`s
    #   as the model generates them, a `ToolCallEvent` for each proposed tool call and a `ToolResultEvent`
    #   once it has run (or been rejected), ending with an `AgentCompletedEvent` carrying the final answer
    #   or an `ApprovalRequiredEvent` if the run paused for human approval.
    #
    # Streaming produces text only - structured types have no valid intermediate state - so bind to a
    # structured type without `enableStreaming` instead. Text the model generates alongside tool calls
    # (e.g. "Let me look that up") is streamed too; in a `stream<string, Error?>` it is separated from the text
    # that follows the tool calls by a blank line. A streamed run makes progress only as the stream is
    # consumed, and a proposed tool call runs only after its `ToolCallEvent` has been read. Closing the stream
    # abandons the run, and the turn is not written to memory, as long as the run has not concluded. A run
    # concludes, and writes the turn, when the event that leads to its end is produced, which can be a few events
    # before the `AgentCompletedEvent` (for example, when a tool call fails authorization, the run concludes with
    # that call's `ToolResultEvent`). Closing the stream after that point does not undo the write.
    # Always read the stream to its end or close it: a `Resume` claims its pending approval when `run` returns, and
    # gives it back only if the stream is closed before it is first read. A stream that is dropped without being
    # read to its end or closed loses the pending approval and, once it has been read, leaves the run's
    # observability span open. The span opens on the first read, on the strand that reads the stream, and is that
    # strand's current span until the run ends, so the model and tool spans of the run are nested under it.
    #
    # Read one streamed run on a session at a time. The check for a pending approval on the session happens when
    # `run` is called, so two streams on one session can both be open. If both reach a pause, the one that pauses
    # later ends with an `Error` instead of replacing the other run's pending approval.
    #
    # **Note:** Calls to this function using the same session ID must be invoked sequentially by the caller,
    # as this operation is not thread-safe.
    #
    # + query - A query to start a new turn (`string`/`Prompt`), or a `Resume` to continue a paused run
    # + sessionId - The ID associated with the agent memory
    # + context - The additional context that can be used during agent tool execution
    # + td - Type descriptor specifying the expected return type format
    # + enableStreaming - Whether to stream the response; requires `td` to be one of the supported stream types
    # + return - The agent's response or an error
    public isolated function run(@display {label: "Query"} anydata|Prompt|Resume query,
            @display {label: "Session ID"} string sessionId = DEFAULT_SESSION_ID,
            Context context = new,
            typedesc<Trace|anydata|stream<string, Error?>|stream<AgentEvent, Error?>> td = <>,
            @display {label: "Enable Streaming"} boolean enableStreaming = false) returns td|Error = @java:Method {
        'class: "io.ballerina.stdlib.ai.Agent"
    } external;

    private isolated function runInternal(@display {label: "Query"} anydata|Prompt|Resume query,
            @display {label: "Session ID"} string sessionId = DEFAULT_SESSION_ID,
            Context context = new,
            typedesc<Trace|anydata|stream<string, Error?>|stream<AgentEvent, Error?>> td = string,
            boolean enableStreaming = false)
            returns Trace|anydata|stream<string, Error?>|stream<AgentEvent, Error?>|Error {

        // `anydata` includes `()`, so this is not caught at compile time - a nil query would
        // otherwise silently run an empty-prompt turn instead of failing fast.
        if query is () {
            return error("Query must not be nil.");
        }
        if enableStreaming {
            return self.runAsStream(query, sessionId, context, td);
        }
        if td !is typedesc<Trace|anydata> {
            return error Error("Set `enableStreaming = true` to receive the agent's response as a stream.");
        }
        PreparedExecution|Trace|anydata|Error prepared = self.prepareExecution(query, sessionId, context, td);
        if prepared is PreparedExecution {
            return self.buildPreparedOutcome(prepared, executeAgentLoop(prepared.agentLoop), td);
        }
        return <Trace|anydata|Error>prepared;
    }

    # Starts a streamed run, returning a stream of the kind `td` asks for.
    #
    # + query - A query to start a new turn (`anydata`/`Prompt`), or a `Resume` to continue a paused run
    # + sessionId - The ID associated with the agent memory
    # + context - The additional context that can be used during agent tool execution
    # + td - Type descriptor specifying the expected stream type
    # + return - A stream of agent events or of answer text, or an error if the run could not be started
    private isolated function runAsStream(anydata|Prompt|Resume query, string sessionId, Context context,
            typedesc<Trace|anydata|stream<string, Error?>|stream<AgentEvent, Error?>> td)
            returns stream<string, Error?>|stream<AgentEvent, Error?>|Error {
        // Probe with empty streams of each supported kind, so the check is exactly "does a stream
        // of this kind belong to `td`" - before the run is started and anything has side effects.
        stream<AgentEvent, Error?> eventProbe = new;
        stream<string, Error?> textProbe = new;
        boolean textOnly;
        if eventProbe.ensureType(td) !is error {
            textOnly = false;
        } else if textProbe.ensureType(td) !is error {
            textOnly = true;
        } else {
            return error Error(string `Streaming is only supported for 'stream<string, ai:Error?>' or ` +
                string `'stream<ai:AgentEvent, ai:Error?>'; found '${td.toString()}'.`);
        }

        // The span of the run is opened when the stream is first read, on the strand that reads it.
        PreparedExecution|Trace|anydata|Error prepared = self.prepareExecution(query, sessionId, context, string,
                deferSpan = true);
        if prepared is Error && prepared !is ApprovalRequiredError {
            return prepared;
        }
        if prepared !is PreparedExecution && prepared !is ApprovalRequiredError {
            return error Error("Unexpected outcome while starting the agent execution.");
        }
        stream<AgentEvent, Error?> events;
        if prepared is PreparedExecution {
            prepared.agentLoop.markStreamed();
            events = new (new AgentEventIterator(self, prepared));
        } else {
            // A previous run on this session is still awaiting a human decision; surface that
            // pause as the stream's only event, just as the non-streaming path returns it.
            AgentEvent[] pausedEvents = [toApprovalRequiredEvent(<ApprovalRequiredError>prepared)];
            events = pausedEvents.toStream();
        }
        return textOnly ? new stream<string, Error?>(new AgentTextIterator(events)) : events;
    }

    # Performs everything that precedes the reasoning-action loop, for both a fresh turn and a
    # `Resume`: the pending-approval guards, the observability span and the loop's initial state.
    #
    # + query - A query to start a new turn (`anydata`/`Prompt`), or a `Resume` to continue a paused run
    # + sessionId - The ID associated with the agent memory
    # + context - The additional context that can be used during agent tool execution
    # + td - Type descriptor specifying the expected return type format
    # + deferSpan - Whether to leave the observability span of a prepared execution unopened, for the
    # caller to open with `PreparedExecution.openSpan` when it starts driving the loop
    # + return - The prepared execution, or the call's outcome if it ends before any reasoning
    isolated function prepareExecution(anydata|Prompt|Resume query, string sessionId, Context context,
            typedesc<Trace|anydata> td, boolean deferSpan = false) returns PreparedExecution|Trace|anydata|Error {
        // A `Resume` input continues a run that paused for human approval instead of starting a
        // new turn; the input type is the sole discriminator between the two.
        if query is Resume {
            return self.prepareResume(sessionId, query.decisions, context, td, deferSpan);
        }

        // Only an agent with at least one approval-gated tool can ever have paused, so only such an
        // agent needs this guard. Skipping it otherwise keeps every non-HITL run off the checkpoint
        // store entirely - no round trip, and no backing storage provisioned for a feature the
        // application never uses.
        if self.hitlEnabled {
            // A prior call on this session may still be awaiting a human decision. Starting a
            // fresh run regardless would silently orphan that pending approval (and, if this new
            // run also happens to pause, `checkpointer.put` would overwrite it outright) - so
            // check first, rather than let a new, unrelated turn interleave with an unresolved one.
            PendingApproval?|Error existingApprovalResult = self.checkpointer.getCheckpoint(sessionId);
            if existingApprovalResult is Error {
                // Trace this earliest guard failure too, matching how `resumeInternal` opens its span
                // before its own guards - otherwise a checkpoint-store failure here goes unobserved.
                observe:InvokeAgentSpan errorSpan = observe:createInvokeAgentSpan(self.systemPrompt.role);
                errorSpan.addId(self.uniqueId);
                errorSpan.addSessionId(sessionId);
                errorSpan.close(existingApprovalResult);
                return existingApprovalResult;
            }
            if existingApprovalResult is PendingApproval {
                if !isPendingApprovalHistoryValid(existingApprovalResult) {
                    log:printWarn("Clearing a corrupted pending approval to allow a new run", sessionId = sessionId);
                    Error? removeErr = self.checkpointer.removeCheckpoint(sessionId);
                    if removeErr is Error {
                        log:printError("Failed to remove the corrupted pending approval", removeErr,
                                sessionId = sessionId);
                    }
                    // Fall through - proceed with a fresh run below.
                } else {
                    return self.buildPendingApprovalTrace(existingApprovalResult, td, toString(query));
                }
            }
        }

        time:Utc startTime = time:utcNow();
        string executionId = uuid:createRandomUuid();
        string queryString = toString(query);
        log:printDebug("Agent execution started",
                executionId = executionId,
                agentId = self.agentId,
                query = queryString,
                sessionId = sessionId
        );

        string systemPrompt = getFomatedSystemPrompt(self.systemPrompt, self.skillCatalog);

        ResponseSchema? responseSchema = ();
        if td !is typedesc<string|Trace> && td is typedesc<anydata> {
            ResponseSchema|Error schema = getResponseSchemaForType(td);
            if schema is Error {
                SpanOpener openErrorSpan = invokeAgentSpanOpener(self.systemPrompt.role, self.uniqueId, sessionId,
                        queryString);
                openErrorSpan(true).close(schema);
                return schema;
            }
            responseSchema = schema;
            systemPrompt += getStructuredOutputInstruction();
        }
        SpanOpener openSpan = invokeAgentSpanOpener(self.systemPrompt.role, self.uniqueId, sessionId, queryString,
                systemPrompt);
        observe:InvokeAgentSpan? span = deferSpan ? () : openSpan(true);
        string|Prompt queryValue = query is Prompt ? query : query.toString();
        Credential? & readonly agentCredential = self.agentCredential;
        string? agentId = agentCredential is Credential ? agentCredential.id : ();
        AgentLoop agentLoop = newRunLoop(self, systemPrompt, queryValue, self.maxIter, self.verbose, agentId,
            sessionId, context, executionId, startTime, responseSchema);
        return {
            agentLoop,
            openSpan,
            span,
            executionId,
            sessionId,
            userMessage: {role: USER, content: queryValue},
            startTime,
            pauseLogMessage: "Agent execution paused pending human approval",
            successLogMessage: "Agent execution completed successfully",
            failedLogMessage: "Agent execution failed"
        };
    }

    # Turns the `ExecutionTrace` of a prepared execution into the agent's public result.
    #
    # + prepared - The execution the trace belongs to
    # + executionTrace - The trace produced by driving the prepared execution's loop
    # + td - Type descriptor specifying the expected return type format
    # + return - The agent's response bound to `td`, or an error
    isolated function buildPreparedOutcome(PreparedExecution prepared, ExecutionTrace executionTrace,
            typedesc<Trace|anydata> td) returns Trace|anydata|Error =>
        self.buildOutcome(prepared.executionId, prepared.userMessage, executionTrace, prepared.startTime, td,
            openedSpan(prepared), prepared.sessionId, prepared.pauseLogMessage, prepared.successLogMessage,
            prepared.failedLogMessage);

    # Builds the `ApprovalRequiredError`/`Trace` for a still-live pending approval, without
    # starting a new run - used when `run()` is called again before the pending decision on
    # `sessionId` has been resolved, so the caller sees the same pause instead of silently
    # starting an unrelated turn that would orphan it.
    #
    # + pendingApproval - The still-live pending approval found for this session
    # + td - Type descriptor specifying the expected return type format
    # + attemptedQuery - The new query that was rejected because a pause is still outstanding,
    #                    recorded on the span so the short-circuited attempt is visible in the trace
    # + return - The agent's response bound to `td`, or an error
    private isolated function buildPendingApprovalTrace(PendingApproval pendingApproval,
            typedesc<Trace|anydata> td, string attemptedQuery) returns Trace|anydata|Error {
        ApprovalRequiredError stillPending = error ApprovalRequiredError(
            string `${pendingApproval.pendingRequests.length()} tool call(s) are still awaiting approval for ` +
                string `session '${pendingApproval.sessionId}'; resume it (pass a Resume) before starting a new run.`,
            requests = pendingApproval.pendingRequests);
        // Safe: `isPendingApprovalHistoryValid` was already checked by the caller.
        ChatUserMessage userMessage =
            <ChatUserMessage>pendingApproval.history[pendingApproval.historyPrefixLength - 1];
        ExecutionTrace shortCircuitTrace = {
            steps: [],
            iterations: pendingApproval.iterations,
            toolCalls: pendingApproval.toolCalls,
            pendingApproval: stillPending
        };
        observe:InvokeAgentSpan span = observe:createInvokeAgentSpan(self.systemPrompt.role);
        span.addId(self.uniqueId);
        span.addSessionId(pendingApproval.sessionId);
        span.addInput(attemptedQuery);
        return self.buildOutcome(pendingApproval.executionId, userMessage, shortCircuitTrace,
            pendingApproval.startTime, td, span, pendingApproval.sessionId,
            "Agent execution already has a pending approval; a new run was started before it was resumed",
            "", "");
    }

    # Prepares the continuation of a run that paused for human approval on `sessionId`, applying the
    # supplied decisions. Reached from `run` when its input is a `Resume`; not a public entry point of its own.
    #
    # + sessionId - The ID associated with the agent memory
    # + decisions - The human's decisions, keyed by `ApprovalRequest.id`
    # + context - The additional context that can be used during agent tool execution
    # + td - Type descriptor specifying the expected return type format
    # + deferSpan - Whether to leave the observability span of the prepared execution unopened
    # + return - The prepared execution, or an error if the resume is rejected
    private isolated function prepareResume(string sessionId, map<HumanDecision> decisions,
            Context context, typedesc<Trace|anydata> td, boolean deferSpan) returns PreparedExecution|Error {
        log:printDebug("Agent resume started",
                agentId = self.agentId,
                sessionId = sessionId
        );

        // A rejected resume (no pending approval, corrupted state, unknown id) still produces one errored
        // span, matching how the fresh-run path traces its own early failures (e.g. a bad `td` schema). A
        // resume has no query; its input is the human's decisions, so even a rejected resume's span shows
        // which decisions were attempted.
        string spanInput = string `resume decisions: ${decisions.toJsonString()}`;
        SpanOpener openRejectedSpan = invokeAgentSpanOpener(self.systemPrompt.role, self.uniqueId, sessionId,
                spanInput);

        // Claimed eagerly (removed from the store immediately, not just on resolution), so a
        // concurrent duplicate resume for the same session finds nothing and fails
        // fast with `ApprovalNotFoundError` instead of also executing the approved tool call.
        // `executeAgentLoop`'s pause branch already unconditionally re-persists a fresh
        // `PendingApproval` if this call pauses again (e.g. another gate still undecided in the
        // same batch), so claiming here composes correctly with that existing flow.
        PendingApproval?|Error pendingApprovalResult = self.checkpointer.takeCheckpoint(sessionId);
        if pendingApprovalResult is Error {
            openRejectedSpan(true).close(pendingApprovalResult);
            return pendingApprovalResult;
        }
        if pendingApprovalResult is () {
            ApprovalNotFoundError notFound =
                error ApprovalNotFoundError("No pending approval found for session '" + sessionId + "'.");
            openRejectedSpan(true).close(notFound);
            return notFound;
        }
        PendingApproval pendingApproval = pendingApprovalResult;
        if !isPendingApprovalHistoryValid(pendingApproval) {
            log:printError("Pending approval has an invalid history snapshot",
                    sessionId = sessionId,
                    historyLength = pendingApproval.history.length(),
                    historyPrefixLength = pendingApproval.historyPrefixLength
            );
            Error corrupted =
                error Error("The pending approval for session '" + sessionId + "' has a corrupted history " +
                    "snapshot and cannot be resumed. This should never happen with the built-in " +
                    "`ShortTermMemory`; check any custom `ShortTermMemoryStore` implementation in use.");
            openRejectedSpan(true).close(corrupted);
            return corrupted;
        }

        // Not the claimed record's fault - nothing was actually resolved - so restore it
        // before returning, rather than leaving it lost after a caller mistake.
        string[] unknownIds = findUnknownApprovalIds(decisions, pendingApproval.pendingRequests);
        if unknownIds.length() > 0 {
            Error? restoreErr = self.restoreClaimedApproval(pendingApproval, sessionId);
            // The caller's mistake is still the error to report; a failed restore is carried as its cause.
            UnknownApprovalIdError unknown = error UnknownApprovalIdError(
                    string `The following ids are not currently pending for session '${sessionId}': ` +
                        unknownIds.toString(), restoreErr);
            openRejectedSpan(true).close(unknown);
            return unknown;
        }

        // The span gets a dedicated child span, so the human's decisions are visible as their own node in
        // the trace, making it clear at a glance where and how a human intervened on resume.
        json resolvedDecisions = from ApprovalRequest req in pendingApproval.pendingRequests
            where decisions.hasKey(req.id)
            select {id: req.id, toolName: req.toolName, outcome: decisions.get(req.id).outcome};

        // Carry the original run's start time forward, so `Trace.startTime` reflects the
        // whole logical run rather than just this resume call.
        time:Utc startTime = pendingApproval.startTime;
        string executionId = pendingApproval.executionId;

        Credential? & readonly agentCredential = self.agentCredential;
        string? agentId = agentCredential is Credential ? agentCredential.id : ();
        // Re-derive the structured-output schema from the caller's `td` rather than persisting it
        // in the checkpoint. `td` is the authoritative return type on resume (it's what the final
        // answer binds to), and the instruction telling the model to use the tool is already in the
        // persisted history, so deriving here reproduces the same tool the original run exposed.
        ResponseSchema? responseSchema = ();
        if td !is typedesc<string|Trace> && td is typedesc<anydata> {
            ResponseSchema|Error schema = getResponseSchemaForType(td);
            if schema is Error {
                openRejectedSpan(true).close(schema);
                return schema;
            }
            responseSchema = schema;
        }
        SpanOpener openSpan = invokeAgentSpanOpener(self.systemPrompt.role, self.uniqueId, sessionId, spanInput,
                resolvedDecisions = resolvedDecisions.cloneReadOnly());
        observe:InvokeAgentSpan? span = deferSpan ? () : openSpan(true);
        AgentLoop agentLoop = newResumeLoop(self, pendingApproval, decisions, self.maxIter,
            self.verbose, agentId, sessionId, context, responseSchema);
        return {
            agentLoop,
            openSpan,
            span,
            executionId,
            sessionId,
            // Safe: `isPendingApprovalHistoryValid` above already guarantees this index is in range.
            userMessage: <ChatUserMessage>pendingApproval.history[pendingApproval.historyPrefixLength - 1],
            startTime,
            claimedApproval: pendingApproval,
            pauseLogMessage: "Agent execution paused again pending human approval",
            successLogMessage: "Agent resume completed successfully",
            failedLogMessage: "Agent resume failed"
        };
    }

    # Re-persists a `PendingApproval` claimed by `take()` before anything was actually resolved (a resume
    # call naming an unknown id, or a resumed stream closed before it was read), so the caller can still
    # resume it instead of losing the pause.
    #
    # + pendingApproval - The claimed pending approval to restore, unchanged
    # + sessionId - The ID associated with the agent memory
    # + return - An error if the pending approval could not be persisted again
    isolated function restoreClaimedApproval(PendingApproval pendingApproval, string sessionId) returns Error? {
        // Another run on the session may have paused since this approval was claimed (for example, while a
        // resumed stream was left unread); its pending approval is kept rather than replaced.
        PendingApproval?|Error existing = self.checkpointer.getCheckpoint(sessionId);
        if existing is Error {
            log:printError("Failed to check the session's pending approval before restoring one", existing,
                    sessionId = sessionId);
            return error Error(string `Failed to restore the pending approval for session '${sessionId}'.`,
                    existing);
        }
        if existing is PendingApproval && existing.executionId != pendingApproval.executionId
                && isPendingApprovalHistoryValid(existing) {
            return error Error(string `The pending approval for session '${sessionId}' was not restored: ` +
                    string `another run on the session is now awaiting human approval.`);
        }
        Error? restoreErr = self.checkpointer.putCheckpoint(pendingApproval);
        if restoreErr is Error {
            log:printError("Failed to restore the claimed pending approval", restoreErr, sessionId = sessionId);
            return error Error(string `Failed to restore the pending approval for session '${sessionId}'.`,
                    restoreErr);
        }
    }

    # Shared by both entry paths of `runInternal` (a fresh turn and a `Resume`): turns an
    # `ExecutionTrace` into the agent's public result - a pause passthrough, a successful answer
    # bound to `td`, or a failure - wrapped in a `Trace` when `td` is `Trace`, otherwise bound to
    # `td` (a `string`, or a concrete `anydata` type parsed from the structured answer).
    #
    # + executionId - Identifier of the logical execution this outcome belongs to
    # + userMessage - The turn's user message, for the returned `Trace`
    # + executionTrace - The trace produced by driving the prepared execution's loop for this call
    # + startTime - The logical run's start time, for the returned `Trace`
    # + td - Type descriptor specifying the expected return type format
    # + span - Observability span for this call, closed with the outcome
    # + sessionId - The ID associated with the agent memory
    # + pauseLogMessage - Message logged when the execution paused for human approval
    # + successLogMessage - Message logged when the execution completed successfully
    # + failedLogMessage - Message logged when the execution failed
    # + return - The agent's response bound to `td`, or an error
    private isolated function buildOutcome(string executionId, ChatUserMessage userMessage,
            ExecutionTrace executionTrace, time:Utc startTime, typedesc<Trace|anydata> td,
            observe:InvokeAgentSpan span, string sessionId, string pauseLogMessage, string successLogMessage,
            string failedLogMessage) returns Trace|anydata|Error {
        boolean withTrace = td is typedesc<Trace>;
        Iteration[] iterations = executionTrace.iterations;
        FunctionCall[]? toolCalls = executionTrace.toolCalls.length() == 0 ? () : executionTrace.toolCalls;

        Error? fatalError = executionTrace.fatalError;
        if fatalError is Error {
            log:printError(failedLogMessage, fatalError,
                    executionId = executionId,
                    agentId = self.agentId,
                    sessionId = sessionId
            );
            span.close(fatalError);
            // Mirror the withTrace wrapping used by the other failure branches, so a caller
            // requesting a `Trace` still gets the iteration/tool-call context on a fatal failure.
            return withTrace
                ? {
                    id: executionId,
                    userMessage,
                    iterations,
                    tools: self.toolSchemas,
                    startTime,
                    endTime: time:utcNow(),
                    output: fatalError,
                    toolCalls
                }
                : fatalError;
        }

        ApprovalRequiredError? pendingApproval = executionTrace.pendingApproval;
        if pendingApproval is ApprovalRequiredError {
            log:printDebug(pauseLogMessage,
                    executionId = executionId,
                    agentId = self.agentId,
                    sessionId = sessionId
            );
            // A pause for human approval is normal control flow, not a failure - closing the span
            // with the `ApprovalRequiredError` would mark it as errored and pollute error metrics.
            // Record what it paused on as a structured output and close the span successfully.
            ApprovalRequest[] requests = pendingApproval.detail().requests;
            span.addOutput(observe:JSON, {
                status: "approval_required",
                pendingCount: requests.length(),
                tools: from ApprovalRequest req in requests select req.toolName
            });
            // Emit a dedicated child span so the pause is visible as its own node in the trace,
            // making it clear at a glance where the run stopped to wait for a human.
            observe:RequestHumanApprovalSpan approvalSpan = observe:createRequestHumanApprovalSpan(sessionId);
            approvalSpan.addPendingCount(requests.length());
            approvalSpan.addRequests(from ApprovalRequest req in requests
                select {id: req.id, toolName: req.toolName, arguments: req.arguments, batchIndex: req.batchIndex});
            approvalSpan.close();
            span.close();
            return withTrace
                ? {
                    id: executionId,
                    userMessage,
                    iterations,
                    tools: self.toolSchemas,
                    startTime,
                    endTime: time:utcNow(),
                    output: pendingApproval,
                    toolCalls
                }
                : pendingApproval;
        }

        do {
            string answer = check getAnswer(executionTrace);
            log:printDebug(successLogMessage,
                    executionId = executionId,
                    agentId = self.agentId,
                    steps = executionTrace.steps.toString(),
                    answer = answer
            );
            span.addOutput(observe:TEXT, answer);
            span.close();

            if td is typedesc<Trace> {
                return {
                    id: executionId,
                    userMessage,
                    iterations,
                    tools: self.toolSchemas,
                    startTime,
                    endTime: time:utcNow(),
                    output: {role: ASSISTANT, content: answer},
                    toolCalls
                };
            }
            if td is typedesc<string> {
                return answer;
            }
            if td is typedesc<anydata> {
                return parseAnswerAsType(answer, td);
            }
            return answer;
        } on fail Error err {
            log:printDebug(failedLogMessage,
                    err,
                    executionId = executionId,
                    agentId = self.agentId,
                    steps = executionTrace.steps.toString()
            );
            span.close(err);

            return withTrace
                ? {
                    id: executionId,
                    userMessage,
                    iterations,
                    tools: self.toolSchemas,
                    startTime,
                    endTime: time:utcNow(),
                    output: err,
                    toolCalls
                }
                : err;
        }
    }

}

# Builds the dedicated final-answer tool that carries the structured-output schema as its parameters.
#
# + parameters - JSON schema describing the expected final-answer structure
# + return - The final-answer tool definition
isolated function getStructuredOutputTool(map<json> parameters) returns ChatCompletionFunctions => {
    name: STRUCTURED_OUTPUT_TOOL,
    description: "Call this tool to deliver the final answer once the task is complete. " +
        "The answer must conform to the tool's parameter schema.",
    parameters
};

# Extracts the final answer from a structured-output tool call as a JSON string.
#
# + toolCall - The structured-output tool call returned by the model
# + responseSchema - The schema used to build the tool, indicating whether the type was wrapped
# + return - The final answer serialized as a JSON string
isolated function getStructuredAnswer(FunctionCall toolCall, ResponseSchema responseSchema) returns string {
    map<json> arguments = toolCall.arguments ?: {};
    json value = responseSchema.isOriginallyJsonObject ? arguments : arguments[RESULT];
    return value.toJsonString();
}

# Derives the structured-output schema for the expected return type. The schema is attached to the
# agent's final-answer tool so the model returns its answer as a schema-constrained tool call rather
# than free-form text.
#
# + td - Type descriptor specifying the expected return type
# + return - The response schema, or an error if a schema cannot be derived for the type
isolated function getResponseSchemaForType(typedesc<anydata> td) returns ResponseSchema|Error {
    typedesc<json>|error jsonTd = td.ensureType();
    if jsonTd is error {
        return error Error("Structured output is not supported for the expected return type", jsonTd);
    }
    return getExpectedResponseSchema(jsonTd);
}

# Builds the instruction, appended to the system prompt, that directs the agent to deliver its final
# answer by calling the structured-output tool instead of replying with free text.
#
# + return - The instruction text
isolated function getStructuredOutputInstruction() returns string =>
    "\n\nWhen you have determined the final answer, you must return it by calling the " +
    "`" + STRUCTURED_OUTPUT_TOOL + "` tool with the answer provided as its arguments. " +
    "Do not provide the final answer as plain text.";

# Parses the agent's final answer into a value of the expected type.
#
# + answer - The agent's final answer (expected to be a JSON value)
# + td - Type descriptor specifying the expected return type
# + return - The bound value, or an error if the answer cannot be parsed into the type
isolated function parseAnswerAsType(string answer, typedesc<anydata> td) returns anydata|Error {
    string trimmed = answer.trim();
    // Strip Markdown code fences (e.g. ```json ... ```) if the model added them.
    if trimmed.startsWith("```") {
        int? newlineIndex = trimmed.indexOf("\n");
        if newlineIndex is int {
            trimmed = trimmed.substring(newlineIndex + 1);
        }
        if trimmed.endsWith("```") {
            trimmed = trimmed.substring(0, trimmed.length() - 3);
        }
        trimmed = trimmed.trim();
    }
    anydata|error result = trimmed.fromJsonStringWithType(td);
    if result is error {
        return error Error(string `Failed to bind the agent's response to the expected type: ${result.message()}`,
                result);
    }
    return result;
}

// `history` must contain, in order, a system message followed by a user message before the
// prefix ends (`run` always appends both - see `agent-utils.bal`), so a valid snapshot has
// `historyPrefixLength >= 2`. The prefix may equal `history.length()` when the very first tool
// call proposed is the one that paused, so `<=` (not `<`) is the correct upper bound.
isolated function isPendingApprovalHistoryValid(PendingApproval pendingApproval) returns boolean {
    ChatMessage[] history = pendingApproval.history;
    int historyPrefixLength = pendingApproval.historyPrefixLength;
    if historyPrefixLength < 2 || historyPrefixLength > history.length() {
        return false;
    }
    // Consumers unchecked-cast these two roles (see agent-utils.bal and the resume path here), so
    // this single check must also guarantee the roles, not just the bounds - otherwise a snapshot
    // from a custom store would panic instead of surfacing the "corrupted history" error.
    return history[0] is ChatSystemMessage && history[historyPrefixLength - 1] is ChatUserMessage;
}

isolated function getAnswer(ExecutionTrace executionTrace) returns string|Error {
    string? answer = executionTrace.answer;
    return answer ?: constructError(executionTrace);
}

isolated function constructError(ExecutionTrace executionTrace) returns Error {
    (ExecutionResult|ExecutionError|Error)[] steps = executionTrace.steps;
    if executionTrace.maxIterationsExceeded {
        return error MaxIterationExceededError("Maximum iteration limit exceeded while processing the query.",
            steps = steps);
    }
    // Validates whether the execution steps contain only one memory error.
    // If there is exactly one memory error, it is returned; otherwise, null is returned.
    if steps.length() == 1 {
        ExecutionResult|ExecutionError|Error step = steps[0];
        if step is ExecutionError && step.'error is MemoryError {
            return <MemoryError>step.'error;
        }
    }
    // A run that stopped on an error (e.g. a failed model call) carries that error as its last step.
    // Surface it as the cause and in the message, since an HTTP 500 body shows only the message.
    if steps.length() > 0 {
        ExecutionResult|ExecutionError|Error lastStep = steps[steps.length() - 1];
        if lastStep is Error {
            return error Error(string `Unable to obtain valid answer from the agent: ${lastStep.message()}`,
                lastStep, steps = steps);
        }
    }
    return error Error("Unable to obtain valid answer from the agent", steps = steps);
}

isolated function getFomatedSystemPrompt(SystemPrompt systemPrompt, string? skillCatalog = ()) returns string {
    string formattedPrompt = string `# Role  
${systemPrompt.role}  

# Instructions  
${systemPrompt.instructions}
`;
    return skillCatalog is () ? formattedPrompt : string `${formattedPrompt}
${skillCatalog}
`;
}
