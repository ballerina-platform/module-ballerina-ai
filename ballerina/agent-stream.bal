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

import ai.observe;

import ballerina/log;
import ballerina/time;

# An event emitted by a streamed agent run (`Agent.run` with `enableStreaming = true`, bound to
# `stream<AgentEvent, Error?>`). A run yields any number of delta, tool-call and tool-result events,
# and ends with exactly one terminal event: `AgentCompletedEvent` or `ApprovalRequiredEvent`.
public type AgentEvent ContentDeltaEvent|ReasoningDeltaEvent|ToolCallEvent|ToolResultEvent
    |ApprovalRequiredEvent|AgentCompletedEvent;

# A fragment of the text the model is generating.
public type ContentDeltaEvent record {|
    # Discriminator identifying the event type
    "content_delta" kind = "content_delta";
    # The text fragment
    string content;
    # The reasoning-action cycle of the run this fragment belongs to
    int iteration;
|};

# A fragment of the model's reasoning/thinking, for models that expose it.
public type ReasoningDeltaEvent record {|
    # Discriminator identifying the event type
    "reasoning_delta" kind = "reasoning_delta";
    # The reasoning fragment
    string reasoning;
    # The reasoning-action cycle of the run this fragment belongs to
    int iteration;
|};

# A tool call proposed by the model, emitted once its streamed fragments have been fully assembled.
public type ToolCallEvent record {|
    # Discriminator identifying the event type
    "tool_call" kind = "tool_call";
    # Name of the tool
    string name;
    # Arguments the model proposed for the call
    map<json> arguments;
    # Identifier of the tool call, if the model provided one
    string id?;
    # The reasoning-action cycle of the run this call belongs to
    int iteration;
|};

# The outcome of a tool call: its output once executed, or the rejection if a human rejected it.
public type ToolResultEvent record {|
    # Discriminator identifying the event type
    "tool_result" kind = "tool_result";
    # Name of the tool
    string name;
    # The observation passed back to the model: the tool's output, or a description of the failure
    string output;
    # Whether the call failed
    boolean isError;
    # Identifier of the tool call, if the model provided one
    string id?;
    # The reasoning-action cycle of the run this result belongs to
    int iteration;
|};

# Terminal event: the run paused because one or more proposed tool calls require human approval.
# Continue it by passing a `Resume` with the decisions to `Agent.run`.
public type ApprovalRequiredEvent record {|
    # Discriminator identifying the event type
    "approval_required" kind = "approval_required";
    # Description of the pause
    string message;
    # The tool calls awaiting a decision
    ApprovalRequest[] requests;
|};

# Terminal event: the run completed with a final answer.
public type AgentCompletedEvent record {|
    # Discriminator identifying the event type
    "completed" kind = "completed";
    # The agent's final answer
    string answer;
|};

# Everything that precedes an agent's reasoning-action loop, prepared by `Agent.prepareExecution`
# and then either driven to completion (`Agent.run`) or one step at a time (a streamed run).
type PreparedExecution record {|
    # The loop to drive
    AgentLoop agentLoop;
    # Opens the observability span for this call
    SpanOpener openSpan;
    # Observability span for this call, closed with the outcome. A streamed run opens it when its stream is first
    # read rather than when `run` returns it (see `AgentEventIterator`); `()` until then.
    observe:InvokeAgentSpan? span = ();
    # Identifier of the logical execution
    string executionId;
    # The ID associated with the agent memory
    string sessionId;
    # The turn's user message, for the returned `Trace`
    ChatUserMessage userMessage;
    # The logical run's start time
    time:Utc startTime;
    # For a resume, the pending approval claimed from the checkpointer
    PendingApproval? claimedApproval = ();
    # Message logged when the execution paused for human approval
    string pauseLogMessage;
    # Message logged when the execution completed successfully
    string successLogMessage;
    # Message logged when the execution failed
    string failedLogMessage;
|};

# Drives a prepared agent execution one step at a time as its event stream is consumed. Each call to
# `next` either pulls the next chunk of the model's streamed response (emitting its text and
# reasoning), or - once the response is complete - executes the proposed tool calls, or starts
# the next reasoning-action cycle. The loop state, human-in-the-loop handling and memory updates
# are shared with the non-streaming path through `AgentLoop`.
class AgentEventIterator {
    private final Agent agent;
    private final PreparedExecution execution;
    private AgentEvent[] pendingEvents = [];
    private stream<ChatMessageChunk, Error?>? chunks = ();
    private ChatMessageChunkAccumulator accumulator = new;
    # Tool calls whose `ToolCallEvent`s are queued; executed on the next pull, once those events have been yielded
    private FunctionCall[]? pendingToolCalls = ();
    # Set once the consumer first pulls from the stream, i.e. once the run may have had side effects
    private boolean started = false;
    # Set when the final answer was streamed as content deltas, rather than produced otherwise
    private boolean answerStreamed = false;
    private boolean done = false;
    # Set by `close`, which can run on another strand while `next` is blocked reading the model or running tools.
    # Read and set under `lock`; every step checks it after each blocking call, so a closed run is dropped there.
    private boolean closed = false;
    private Error? terminalError = ();
    # A claimed pending approval that `close` has yet to restore; kept until a restore succeeds, so `close` can retry
    private PendingApproval? approvalToRestore = ();

    isolated function init(Agent agent, PreparedExecution execution) {
        self.agent = agent;
        self.execution = execution;
    }

    public isolated function next() returns record {|AgentEvent value;|}|Error? {
        while true {
            if self.pendingEvents.length() > 0 {
                return {value: self.pendingEvents.shift()};
            }
            if self.done {
                Error? err = self.terminalError;
                self.terminalError = ();
                return err;
            }
            if !self.started {
                // The span is opened on the strand that reads the stream, rather than on the caller's strand
                // when `run` returns the stream: there it would remain the current span after `run` returned,
                // and the caller's later spans would be nested under it. Opened here, it is the parent of the
                // model and tool spans of the run, and closing it restores this strand's own current span.
                _ = openedSpan(self.execution);
                self.started = true;
                self.execution.agentLoop.markStarted();
            }
            // A custom model provider or tool may panic. The eager path turns a panic into an error at the
            // `Agent.run` boundary, but a streamed run executes after that call has returned, so trap it here.
            error? panicked = trap self.step();
            if self.isClosed() {
                // Closed while this step was blocked: whatever it produced is dropped.
                return ();
            }
            if panicked is error {
                self.failWith(panicked);
            }
        }
    }

    # Runs the next unit of work: the queued tool calls, the next chunk of the model's response, or the next step.
    private isolated function step() {
        FunctionCall[]? toolCalls = self.pendingToolCalls;
        if toolCalls is FunctionCall[] {
            self.pendingToolCalls = ();
            IterationResult result = self.execution.agentLoop.executor.act(toolCalls);
            if self.isClosed() {
                return;
            }
            self.handleIterationResult(result);
            return;
        }
        stream<ChatMessageChunk, Error?>? chunks = self.chunks;
        if chunks is () {
            self.advance();
        } else {
            self.consumeChunk(chunks);
        }
    }

    # Ends the stream with an error after a panic, closing the model's stream and the span without writing the
    # turn to memory.
    #
    # + panicked - The error the panic carried
    private isolated function failWith(error panicked) {
        if self.isClosed() {
            return;
        }
        self.done = true;
        self.pendingEvents = [];
        self.pendingToolCalls = ();
        stream<ChatMessageChunk, Error?>? chunks = self.chunks;
        self.chunks = ();
        if chunks !is () {
            error? closeErr = trap chunks.close();
            if closeErr is error {
                log:printDebug("Failed to close the model's stream after a panic", closeErr,
                        executionId = self.execution.executionId);
            }
        }
        Error err = error Error("Unable to obtain valid answer from the agent", panicked);
        log:printError(self.execution.failedLogMessage, err,
                executionId = self.execution.executionId,
                sessionId = self.execution.sessionId
        );
        openedSpan(self.execution).close(err);
        self.terminalError = err;
    }

    # Abandons the run if it has not completed: closes the model's stream and the span without
    # writing the turn to memory. A resume that has not started yet restores its claimed pending
    # approval, so it can still be resumed. If that restore fails, its error is returned and a
    # later `close` retries it.
    #
    # + return - An error if restoring the claimed pending approval or closing the model's stream fails
    public isolated function close() returns Error? {
        Error? closeErr = ();
        boolean wasClosed;
        lock {
            wasClosed = self.closed;
            self.closed = true;
        }
        boolean closeSpan = false;
        if !wasClosed && !self.done {
            self.done = true;
            self.pendingEvents = [];
            self.pendingToolCalls = ();
            stream<ChatMessageChunk, Error?>? chunks = self.chunks;
            self.chunks = ();
            if chunks !is () {
                // A custom provider's stream may panic on close; the run is abandoned either way.
                Error?|error result = trap chunks.close();
                closeErr = result is Error ? result : result is error ? error Error("Failed to close the model's stream", result) : ();
            }
            PendingApproval? claimedApproval = self.execution.claimedApproval;
            if claimedApproval is PendingApproval && !self.started {
                self.approvalToRestore = claimedApproval;
            }
            log:printDebug("Agent event stream closed before the run completed",
                    executionId = self.execution.executionId,
                    sessionId = self.execution.sessionId
            );
            closeSpan = true;
        }
        Error? restoreErr = ();
        PendingApproval? approvalToRestore = self.approvalToRestore;
        if approvalToRestore is PendingApproval {
            restoreErr = self.agent.restoreClaimedApproval(approvalToRestore, self.execution.sessionId);
            if restoreErr is () {
                self.approvalToRestore = ();
            }
        }
        if closeSpan {
            // A stream closed before it was read still records the call, as a span opened and closed here. A resume
            // that was never read applied no decisions, so its span doesn't record them, and the span carries a
            // failed restore.
            openedSpan(self.execution, recordDecisions = self.started).close(restoreErr);
        }
        return restoreErr ?: closeErr;
    }

    private isolated function isClosed() returns boolean {
        lock {
            return self.closed;
        }
    }

    # Starts the next step of the loop: a pending resume step, the next reasoning-action cycle, or
    # the loop's conclusion.
    private isolated function advance() {
        Executor executor = self.execution.agentLoop.executor;
        if !executor.hasNext() {
            self.finish();
            return;
        }
        (ExecutionResult|ExecutionError)[]|BatchApprovalPending? seededStep = executor.takeSeededStep();
        if seededStep !is () {
            self.handleIterationResult(seededStep);
            return;
        }
        if !executor.startReasoningCycle() {
            self.finish();
            return;
        }
        stream<ChatMessageChunk, Error?>|Error chunks = executor.reasonAsStream();
        if chunks is Error {
            self.handleIterationResult(chunks);
            return;
        }
        self.chunks = chunks;
        self.accumulator = new;
    }

    # Pulls the next chunk of the model's response, or acts on the response once it is complete.
    #
    # + chunks - The model's chunk stream for the current reasoning-action cycle
    private isolated function consumeChunk(stream<ChatMessageChunk, Error?> chunks) {
        record {|ChatMessageChunk value;|}|Error? next = chunks.next();
        if self.isClosed() {
            // `close` closed the model's stream while this read was blocked on it.
            return;
        }
        if next is record {|ChatMessageChunk value;|} {
            ChatMessageChunk chunk = next.value;
            self.accumulator.add(chunk);
            int iteration = self.execution.agentLoop.currentCycleNumber();
            string? reasoning = chunk.reasoning;
            if reasoning is string && reasoning.length() > 0 {
                ReasoningDeltaEvent event = {reasoning, iteration};
                self.pendingEvents.push(event);
            }
            string? content = chunk.content;
            if content is string && content.length() > 0 {
                ContentDeltaEvent event = {content, iteration};
                self.pendingEvents.push(event);
            }
            return;
        }
        self.chunks = ();
        if next is Error {
            Error? closeErr = chunks.close();
            if closeErr is Error {
                log:printDebug("Failed to close the model's stream after it failed", closeErr,
                        executionId = self.execution.executionId);
            }
            self.handleIterationResult(next);
            return;
        }

        Executor executor = self.execution.agentLoop.executor;
        ChatAssistantMessage|Error response = self.accumulator.toAssistantMessage();
        if response is Error {
            self.handleIterationResult(response);
            return;
        }
        FunctionCall[]|string|Error llmResponse = executor.interpretStreamedResponse(response);
        if llmResponse is Error {
            self.handleIterationResult(llmResponse);
            return;
        }
        if llmResponse is string {
            self.answerStreamed = true;
            self.handleIterationResult(executor.act(llmResponse));
            return;
        }
        int iteration = self.execution.agentLoop.currentCycleNumber();
        foreach FunctionCall call in llmResponse {
            ToolCallEvent event = {name: call.name, arguments: call.arguments ?: {}, iteration};
            string? id = call.id;
            if id is string {
                event.id = id;
            }
            self.pendingEvents.push(event);
        }
        // The tool calls are announced first and executed on the next pull, so the consumer sees each
        // `ToolCallEvent` before a slow tool runs, and can close the stream before any tool runs at all.
        self.pendingToolCalls = llmResponse;
    }

    # Emits the tool results of a completed cycle and folds the cycle into the loop state.
    #
    # + result - The result of the reasoning-action cycle
    private isolated function handleIterationResult(IterationResult result) {
        if result is (ExecutionResult|ExecutionError)[] {
            int iteration = self.execution.agentLoop.currentCycleNumber();
            int[] rejectedPositions = self.execution.agentLoop.executor.takeRejectedPositions();
            foreach int i in 0 ..< result.length() {
                boolean rejected = rejectedPositions.indexOf(i) !is ();
                self.pendingEvents.push(toToolResultEvent(result[i], iteration, rejected));
            }
        }
        if self.execution.agentLoop.processIteration(result) {
            self.finish();
        }
    }

    # Concludes the loop and emits its terminal event, or records the error that ends the stream.
    private isolated function finish() {
        if self.isClosed() {
            // A closed run is abandoned: it doesn't write memory, and `close` already closed its span.
            return;
        }
        self.done = true;
        AgentLoop agentLoop = self.execution.agentLoop;
        ExecutionTrace executionTrace = agentLoop.finish();
        Trace|anydata|Error outcome = self.agent.buildPreparedOutcome(self.execution, executionTrace, string);
        if outcome is ApprovalRequiredError {
            self.pendingEvents.push(toApprovalRequiredEvent(outcome));
        } else if outcome is Error {
            self.terminalError = outcome;
        } else if outcome is string {
            if !self.answerStreamed && outcome.length() > 0 {
                // The answer was not produced by the model's stream (e.g. an authorization failure
                // message), so emit it as content too - text-only consumers see only content deltas.
                ContentDeltaEvent event = {content: outcome, iteration: agentLoop.currentCycleNumber()};
                self.pendingEvents.push(event);
            }
            AgentCompletedEvent event = {answer: outcome};
            self.pendingEvents.push(event);
        } else {
            self.terminalError = error Error("Unexpected outcome of the streamed agent execution.");
        }
    }
}

# Opens the `InvokeAgentSpan` of one call of `Agent.run`.
type SpanOpener isolated function (boolean recordDecisions) returns observe:InvokeAgentSpan;

# Returns a `SpanOpener` for an `InvokeAgentSpan` with the given details.
#
# + agentName - The agent's role, which names the span
# + agentId - The agent's unique ID
# + sessionId - The ID associated with the agent memory
# + input - The call's input: the query, or the decisions of a resume
# + systemInstruction - The system prompt of a fresh run
# + resolvedDecisions - For a resume, the decisions it applies, recorded on a `ResolveHumanApprovalSpan`
#   opened and closed as a child of the span
# + return - A function that opens the span
isolated function invokeAgentSpanOpener(string agentName, string agentId, string sessionId, string input,
        string? systemInstruction = (), json & readonly resolvedDecisions = ()) returns SpanOpener {
    return isolated function(boolean recordDecisions) returns observe:InvokeAgentSpan {
        observe:InvokeAgentSpan span = observe:createInvokeAgentSpan(agentName);
        span.addId(agentId);
        span.addSessionId(sessionId);
        span.addInput(input);
        string? instruction = systemInstruction;
        if instruction is string {
            span.addSystemInstruction(instruction);
        }
        if recordDecisions && resolvedDecisions !is () {
            observe:ResolveHumanApprovalSpan resolveSpan = observe:createResolveHumanApprovalSpan(sessionId);
            resolveSpan.addDecisions(resolvedDecisions);
            resolveSpan.close();
        }
        return span;
    };
}

# Returns the observability span of a prepared execution, opening it first if it is not open yet.
#
# + execution - The prepared execution
# + recordDecisions - Whether a resume's span records the decisions it applies; `false` for a resume that never ran
# + return - The execution's span
isolated function openedSpan(PreparedExecution execution, boolean recordDecisions = true) returns observe:InvokeAgentSpan {
    observe:InvokeAgentSpan? span = execution.span;
    if span is observe:InvokeAgentSpan {
        return span;
    }
    SpanOpener openSpan = execution.openSpan;
    observe:InvokeAgentSpan opened = openSpan(recordDecisions);
    execution.span = opened;
    return opened;
}

# Separates the text of one reasoning-action cycle from the text of the previous one in a text stream.
const string CYCLE_TEXT_SEPARATOR = "\n\n";

# Projects an agent event stream onto the answer text (`stream<string, Error?>`), yielding each
# content fragment. Text written before tool calls is separated from the text that follows them by a
# blank line. A pause for human approval ends the stream with an `ApprovalRequiredError`.
class AgentTextIterator {
    private final stream<AgentEvent, Error?> events;
    # The cycle of the last content fragment yielded; `0` until one has been
    private int lastCycle = 0;
    # Set when a tool call or tool result came after the last content fragment yielded
    private boolean toolEventSinceText = false;

    isolated function init(stream<AgentEvent, Error?> events) {
        self.events = events;
    }

    public isolated function next() returns record {|string value;|}|Error? {
        while true {
            record {|AgentEvent value;|}|Error? next = self.events.next();
            if next !is record {|AgentEvent value;|} {
                return next;
            }
            AgentEvent event = next.value;
            if event is ContentDeltaEvent {
                // Tool events between two fragments mean they belong to different steps, even in the same cycle
                // (for example, a message the run concludes with after a tool call fails authorization).
                boolean newStep = event.iteration != self.lastCycle || self.toolEventSinceText;
                string text = self.lastCycle != 0 && newStep ? CYCLE_TEXT_SEPARATOR + event.content : event.content;
                self.lastCycle = event.iteration;
                self.toolEventSinceText = false;
                return {value: text};
            }
            if event is ToolCallEvent || event is ToolResultEvent {
                self.toolEventSinceText = true;
            }
            if event is ApprovalRequiredEvent {
                return error ApprovalRequiredError(event.message, requests = event.requests);
            }
        }
    }

    public isolated function close() returns Error? {
        return self.events.close();
    }
}

# The fragments of one streamed tool call, accumulated across chunks by `index`.
type ToolCallFragments record {|
    # Index correlating the fragments of this tool call
    int index;
    # The order in which the call was first seen, for calls that share an index
    int 'order = 0;
    # Identifier of the tool call
    string? id = ();
    # Name of the function to call
    string? name = ();
    # The concatenated JSON-string fragments of the function arguments
    string arguments = "";
|};

# Assembles the chunks of a streamed model response into a `ChatAssistantMessage`: concatenates
# the content and groups tool-call fragments by `index`, parsing each call's arguments once the
# response is complete.
class ChatMessageChunkAccumulator {
    private string content = "";
    private map<ToolCallFragments> toolCalls = {};
    # The key of the call currently being assembled at each `index`; a new call at the same index gets a new key
    private map<string> keyByIndex = {};
    private FinishReason? finishReason = ();

    isolated function add(ChatMessageChunk chunk) {
        string? content = chunk.content;
        if content is string {
            self.content += content;
        }
        ToolCallChunk[]? toolCallChunks = chunk.toolCalls;
        if toolCallChunks is ToolCallChunk[] {
            foreach ToolCallChunk fragment in toolCallChunks {
                string? id = fragment?.id;
                string? name = fragment?.name;
                // Empty values carry nothing; a provider that repeats the fields may send them empty.
                id = id == "" ? () : id;
                name = name == "" ? () : name;
                string indexKey = fragment.index.toString();
                string key = self.keyByIndex[indexKey] ?: indexKey;
                ToolCallFragments? current = self.toolCalls[key];
                string? currentId = current is ToolCallFragments ? current.id : ();
                if id is string && currentId is string && id != currentId {
                    // A different call at the same index: some providers send each complete call with index 0.
                    key = string `${indexKey}:${self.toolCalls.length()}`;
                    current = ();
                }
                self.keyByIndex[indexKey] = key;
                ToolCallFragments toolCall = current ?: {index: fragment.index, 'order: self.toolCalls.length()};
                if id is string {
                    toolCall.id = id;
                }
                if name is string {
                    toolCall.name = name;
                }
                string? arguments = fragment?.arguments;
                if arguments is string {
                    toolCall.arguments += arguments;
                }
                self.toolCalls[key] = toolCall;
            }
        }
        FinishReason? finishReason = chunk.finishReason;
        if finishReason !is () {
            self.finishReason = finishReason;
        }
    }

    isolated function toAssistantMessage() returns ChatAssistantMessage|Error {
        ToolCallFragments[] fragments = from ToolCallFragments toolCall in self.toolCalls
            order by toolCall.index ascending, toolCall.'order ascending
            select toolCall;
        if fragments.length() > 0 && self.finishReason == LENGTH {
            return error LlmInvalidGenerationError(
                "The model's response was truncated before its tool calls were complete.");
        }
        if fragments.length() > 0 && self.finishReason == OTHER {
            // Stopped for a provider-specific reason: the calls' arguments may be incomplete, so they aren't run.
            return error LlmInvalidGenerationError(
                "The model stopped for a provider-specific reason before its tool calls were complete.");
        }
        // An answer cut off by the token limit or stopped by the content filter is not a final answer, as with
        // `generateAsStream`: it is not reported as complete or written to memory.
        check incompleteAnswerError(self.finishReason);
        FunctionCall[] calls = [];
        foreach ToolCallFragments fragment in fragments {
            string? name = fragment.name;
            if name is () || name.length() == 0 {
                return error LlmInvalidGenerationError(
                    string `The streamed tool call at index ${fragment.index} has no function name.`);
            }
            FunctionCall call = {name, arguments: check parseToolCallArguments(name, fragment.arguments)};
            string? id = fragment.id;
            if id is string {
                call.id = id;
            }
            calls.push(call);
        }
        // Without tool calls the text is the answer, even when empty, as on the non-streaming path.
        return {
            role: ASSISTANT,
            content: calls.length() == 0 || self.content.length() > 0 ? self.content : (),
            toolCalls: calls.length() > 0 ? calls : ()
        };
    }
}

isolated function parseToolCallArguments(string toolName, string rawArguments)
        returns map<json>|LlmInvalidGenerationError {
    string trimmed = rawArguments.trim();
    if trimmed.length() == 0 {
        return {};
    }
    json|error parsed = trimmed.fromJsonString();
    if parsed is map<json> {
        return parsed;
    }
    return error LlmInvalidGenerationError(
        string `Invalid or malformed arguments received in the streamed call to tool '${toolName}'.`,
        parsed is error ? parsed : ());
}

isolated function toToolResultEvent(ExecutionResult|ExecutionError step, int iteration, boolean rejected = false)
        returns ToolResultEvent {
    if step is ExecutionResult {
        ToolResultEvent event = {
            name: step.tool.name,
            output: getObservationString(step.observation),
            // A call a human rejected is reported as a failed call, though its observation is plain text.
            isError: rejected || step.observation is error,
            iteration
        };
        string? id = step.tool.id;
        if id is string {
            event.id = id;
        }
        return event;
    }
    FunctionCall|error call = step.llmResponse.cloneWithType();
    ToolResultEvent event = {
        name: call is FunctionCall ? call.name : "",
        output: step.observation,
        isError: true,
        iteration
    };
    if call is FunctionCall {
        string? id = call.id;
        if id is string {
            event.id = id;
        }
    }
    return event;
}

isolated function toApprovalRequiredEvent(ApprovalRequiredError pause) returns ApprovalRequiredEvent => {
    message: pause.message(),
    requests: pause.detail().requests
};
