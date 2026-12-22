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

import ballerina/jballerina.java;
import ballerina/lang.runtime;
import ballerina/test;

isolated function getWeatherMock(string city) returns string => string `31C and sunny in ${city}`;

isolated function getTimeMock(string city) returns string => string `10:00 in ${city}`;

final ToolConfig streamWeatherTool = {
    name: "getWeather",
    description: "Gets the current weather of a city",
    parameters: {properties: {city: {'type: STRING}}},
    caller: getWeatherMock
};

final ToolConfig streamTimeTool = {
    name: "getTime",
    description: "Gets the current time of a city",
    parameters: {properties: {city: {'type: STRING}}},
    caller: getTimeMock
};

const STREAM_PRELUDE = "Let me check.";
const STREAM_FINAL_ANSWER = "It is 31C and sunny in Colombo at 10:00 in Colombo.";

// On the first turn, says it will look things up and proposes two tool calls in parallel; once
// both tool results are in the history, answers with them.
public isolated client class WeatherMockLLM {
    *ModelProvider;

    isolated remote function chat(ChatMessage[]|ChatUserMessage messages, ChatCompletionFunctions[] tools = [],
            string? stop = ()) returns ChatAssistantMessage|Error {
        ChatMessage[] msgs;
        if messages is ChatUserMessage {
            msgs = [messages];
        } else {
            msgs = messages;
        }
        string[] results = [];
        foreach ChatMessage message in msgs {
            if message is ChatFunctionMessage {
                results.push(message.content ?: "");
            }
        }
        if results.length() < 2 {
            return {
                role: ASSISTANT,
                content: STREAM_PRELUDE,
                toolCalls: [
                    {name: "getWeather", arguments: {city: "Colombo"}, id: "call-weather"},
                    {name: "getTime", arguments: {city: "Colombo"}, id: "call-time"}
                ]
            };
        }
        return {role: ASSISTANT, content: string `It is ${results[0]} at ${results[1]}.`};
    }

    isolated remote function generate(Prompt prompt, typedesc<anydata> td = <>) returns td|Error = @java:Method {
        'class: "io.ballerina.lib.ai.MockGenerator"
    } external;

    isolated remote function chatAsStream(ChatMessage[]|ChatUserMessage messages,
            ChatCompletionFunctions[] tools = [], string? stop = ()) returns stream<ChatMessageChunk, Error?>|Error {
        return error Error("chatAsStream not implemented in WeatherMockLLM");
    }

    isolated remote function generateAsStream(Prompt prompt) returns stream<string, Error?>|Error {
        return error Error("generateAsStream not implemented");
    }
}

// Adds streaming to any non-streaming mock: `chatAsStream` streams the wrapped model's `chat`
// response the way a real provider does - content in small fragments, and each tool call as a
// first fragment carrying its id and name followed by argument fragments, interleaved across
// parallel calls and correlated by `index`.
public isolated client class StreamingMockLLM {
    *ModelProvider;
    private final ModelProvider inner;

    isolated function init(ModelProvider inner) {
        self.inner = inner;
    }

    isolated remote function chat(ChatMessage[]|ChatUserMessage messages, ChatCompletionFunctions[] tools = [],
            string? stop = ()) returns ChatAssistantMessage|Error {
        return self.inner->chat(messages, tools, stop);
    }

    isolated remote function generate(Prompt prompt, typedesc<anydata> td = <>) returns td|Error = @java:Method {
        'class: "io.ballerina.lib.ai.MockGenerator"
    } external;

    isolated remote function chatAsStream(ChatMessage[]|ChatUserMessage messages,
            ChatCompletionFunctions[] tools = [], string? stop = ()) returns stream<ChatMessageChunk, Error?>|Error {
        ChatAssistantMessage response = check self.inner->chat(messages, tools, stop);
        return toChunks(response).toStream();
    }

    isolated remote function generateAsStream(Prompt prompt) returns stream<string, Error?>|Error {
        return error Error("generateAsStream not implemented");
    }
}

// Streams a tool call whose argument fragments never form valid JSON.
public isolated client class MalformedArgumentsStreamMockLLM {
    *ModelProvider;

    isolated remote function chat(ChatMessage[]|ChatUserMessage messages, ChatCompletionFunctions[] tools = [],
            string? stop = ()) returns ChatAssistantMessage|Error {
        return error Error("chat not implemented in MalformedArgumentsStreamMockLLM");
    }

    isolated remote function generate(Prompt prompt, typedesc<anydata> td = <>) returns td|Error = @java:Method {
        'class: "io.ballerina.lib.ai.MockGenerator"
    } external;

    isolated remote function chatAsStream(ChatMessage[]|ChatUserMessage messages,
            ChatCompletionFunctions[] tools = [], string? stop = ()) returns stream<ChatMessageChunk, Error?>|Error {
        ChatMessageChunk[] chunks = [
            {role: ASSISTANT, toolCalls: [{index: 0, id: "call-1", name: "getWeather"}]},
            {role: ASSISTANT, toolCalls: [{index: 0, arguments: "{\"city\": "}]},
            {role: ASSISTANT, finishReason: TOOL_CALLS}
        ];
        return chunks.toStream();
    }

    isolated remote function generateAsStream(Prompt prompt) returns stream<string, Error?>|Error {
        return error Error("generateAsStream not implemented");
    }
}

isolated function toChunks(ChatAssistantMessage message) returns ChatMessageChunk[] {
    ChatMessageChunk[] chunks = [];
    string? content = message.content;
    if content is string {
        int i = 0;
        while i < content.length() {
            int end = int:min(i + 4, content.length());
            chunks.push({role: ASSISTANT, content: content.substring(i, end)});
            i = end;
        }
    }
    FunctionCall[]? toolCalls = message.toolCalls;
    if toolCalls is FunctionCall[] {
        foreach int index in 0 ..< toolCalls.length() {
            ToolCallChunk first = {index, name: toolCalls[index].name};
            string? id = toolCalls[index].id;
            if id is string {
                first.id = id;
            }
            chunks.push({role: ASSISTANT, toolCalls: [first]});
        }
        string[] arguments = from FunctionCall call in toolCalls select (call.arguments ?: {}).toJsonString();
        int position = 0;
        boolean pending = true;
        while pending {
            pending = false;
            foreach int index in 0 ..< arguments.length() {
                string args = arguments[index];
                if position < args.length() {
                    int end = int:min(position + 5, args.length());
                    chunks.push({role: ASSISTANT, toolCalls: [{index, arguments: args.substring(position, end)}]});
                    pending = true;
                }
            }
            position += 5;
        }
    }
    chunks.push({role: ASSISTANT, finishReason: toolCalls is FunctionCall[] ? TOOL_CALLS : STOP});
    return chunks;
}

function newWeatherAgent() returns Agent|error => new ({
    systemPrompt: {role: "Weather Agent", instructions: "Answer weather questions using the tools"},
    model: new StreamingMockLLM(new WeatherMockLLM()),
    tools: [streamWeatherTool, streamTimeTool]
});

function collectEvents(stream<AgentEvent, Error?> events) returns [AgentEvent[], Error?] {
    AgentEvent[] collected = [];
    while true {
        record {|AgentEvent value;|}|Error? next = events.next();
        if next is () || next is Error {
            return [collected, next];
        }
        collected.push(next.value);
    }
}

function collectText(stream<string, Error?> text) returns [string, Error?] {
    string collected = "";
    while true {
        record {|string value;|}|Error? next = text.next();
        if next is () || next is Error {
            return [collected, next];
        }
        collected += next.value;
    }
}

function joinContent(AgentEvent[] events) returns string {
    string content = "";
    foreach AgentEvent event in events {
        if event is ContentDeltaEvent {
            content += event.content;
        }
    }
    return content;
}

@test:Config
function testStreamingEventsWithParallelToolCalls() returns error? {
    Agent agent = check newWeatherAgent();
    stream<AgentEvent, Error?> events = check agent.run("Weather in Colombo?", "stream-events-session",
        enableStreaming = true);
    var [collected, err] = collectEvents(events);
    test:assertEquals(err, ());

    ToolCallEvent[] toolCalls = [];
    ToolResultEvent[] toolResults = [];
    foreach AgentEvent event in collected {
        if event is ToolCallEvent {
            toolCalls.push(event);
        } else if event is ToolResultEvent {
            toolResults.push(event);
        }
    }
    test:assertEquals(toolCalls.length(), 2);
    test:assertEquals(toolCalls[0].name, "getWeather");
    test:assertEquals(toolCalls[0].arguments, {city: "Colombo"});
    test:assertEquals(toolCalls[0].id, "call-weather");
    test:assertEquals(toolCalls[0].iteration, 1);
    test:assertEquals(toolCalls[1].name, "getTime");
    test:assertEquals(toolCalls[1].arguments, {city: "Colombo"});

    test:assertEquals(toolResults.length(), 2);
    test:assertEquals(toolResults[0].name, "getWeather");
    test:assertEquals(toolResults[0].output, "31C and sunny in Colombo");
    test:assertFalse(toolResults[0].isError);
    test:assertEquals(toolResults[1].output, "10:00 in Colombo");

    // Text streamed before the tool calls is emitted too, followed by the final answer's fragments.
    test:assertEquals(joinContent(collected), STREAM_PRELUDE + STREAM_FINAL_ANSWER);
    AgentEvent last = collected[collected.length() - 1];
    test:assertTrue(last is AgentCompletedEvent);
    if last is AgentCompletedEvent {
        test:assertEquals(last.answer, STREAM_FINAL_ANSWER);
    }
}

@test:Config
function testStreamingText() returns error? {
    Agent agent = check newWeatherAgent();
    stream<string, Error?> text = check agent.run("Weather in Colombo?", "stream-text-session", enableStreaming = true);
    var [collected, err] = collectText(text);
    test:assertEquals(err, ());
    // The text of the tool-calling cycle and the text of the answering cycle are told apart.
    test:assertEquals(collected, STREAM_PRELUDE + CYCLE_TEXT_SEPARATOR + STREAM_FINAL_ANSWER);
}

@test:Config
function testStreamedRunWritesSameMemoryAsRun() returns error? {
    Agent agent = check newWeatherAgent();
    string answer = check agent.run("Weather in Colombo?", "memory-run-session");
    test:assertEquals(answer, STREAM_FINAL_ANSWER);

    stream<AgentEvent, Error?> events = check agent.run("Weather in Colombo?", "memory-stream-session",
        enableStreaming = true);
    var [_, err] = collectEvents(events);
    test:assertEquals(err, ());

    ChatMessage[] runHistory = check agent.memory.get("memory-run-session");
    ChatMessage[] streamHistory = check agent.memory.get("memory-stream-session");
    test:assertEquals(streamHistory.toString(), runHistory.toString());
}

@test:Config
function testStreamingRejectsNonStreamType() returns error? {
    Agent agent = check newWeatherAgent();
    string|Error result = agent.run("Weather in Colombo?", "stream-type-session", enableStreaming = true);
    test:assertTrue(result is Error);
    if result is Error {
        test:assertTrue(result.message().startsWith("Streaming is only supported for"), result.message());
    }
}

@test:Config
function testStreamTypeRequiresStreamingFlag() returns error? {
    Agent agent = check newWeatherAgent();
    stream<AgentEvent, Error?>|Error result = agent.run("Weather in Colombo?", "stream-flag-session");
    test:assertTrue(result is Error);
    if result is Error {
        test:assertTrue(result.message().includes("enableStreaming = true"), result.message());
    }
}

@test:Config
function testStreamingHumanInTheLoopPauseAndResume() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(new HitlMockLLM()),
        tools: [hitlRefundTool]
    });
    string sessionId = "stream-hitl-session";
    stream<AgentEvent, Error?> events = check agent.run("Refund order ORD-1", sessionId, enableStreaming = true);
    var [collected, err] = collectEvents(events);
    test:assertEquals(err, ());
    AgentEvent last = collected[collected.length() - 1];
    if last !is ApprovalRequiredEvent {
        test:assertFail("Expected the stream to end with an ApprovalRequiredEvent");
    }
    test:assertEquals(last.requests.length(), 1);
    test:assertEquals(last.requests[0].toolName, "issueRefund");
    test:assertEquals(last.requests[0].arguments, {"orderId": "ORD-1", "amount": 50});

    Resume resume = {decisions: {[last.requests[0].id]: {outcome: APPROVE}}};
    stream<AgentEvent, Error?> resumed = check agent.run(resume, sessionId, enableStreaming = true);
    var [resumedEvents, resumeErr] = collectEvents(resumed);
    test:assertEquals(resumeErr, ());
    AgentEvent first = resumedEvents[0];
    if first !is ToolResultEvent {
        test:assertFail("Expected the resumed stream to start with the approved call's result");
    }
    test:assertEquals(first.name, "issueRefund");
    test:assertEquals(first.output, "Refunded 50.0 for ORD-1");
    AgentEvent completed = resumedEvents[resumedEvents.length() - 1];
    if completed !is AgentCompletedEvent {
        test:assertFail("Expected the resumed stream to end with an AgentCompletedEvent");
    }
    test:assertTrue(completed.answer.includes("Refunded 50.0 for ORD-1"), completed.answer);
}

@test:Config
function testStreamingTextPauseEndsWithApprovalRequiredError() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(new HitlMockLLM()),
        tools: [hitlRefundTool]
    });
    stream<string, Error?> text = check agent.run("Refund order ORD-1", "stream-text-hitl-session", enableStreaming = true);
    var [_, err] = collectText(text);
    test:assertTrue(err is ApprovalRequiredError);
}

@test:Config
function testStreamingPendingApprovalBlocksNewRun() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(new HitlMockLLM()),
        tools: [hitlRefundTool]
    });
    string sessionId = "stream-hitl-guard-session";
    string|Error paused = agent.run("Refund order ORD-1", sessionId);
    test:assertTrue(paused is ApprovalRequiredError);

    stream<AgentEvent, Error?> events = check agent.run("Something else", sessionId, enableStreaming = true);
    var [collected, err] = collectEvents(events);
    test:assertEquals(err, ());
    test:assertEquals(collected.length(), 1);
    test:assertTrue(collected[0] is ApprovalRequiredEvent);
}

@test:Config
function testStreamingMalformedToolArguments() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Weather Agent", instructions: "Answer weather questions"},
        model: new MalformedArgumentsStreamMockLLM(),
        tools: [streamWeatherTool]
    });
    stream<AgentEvent, Error?> events = check agent.run("Weather?", "stream-malformed-session", enableStreaming = true);
    var [_, err] = collectEvents(events);
    // As with a non-streamed run, an LLM failure ends the run with the failed step attached.
    if err !is Error {
        test:assertFail("Expected the stream to end with an error");
    }
    // The message carries the underlying reason, as it does on a non-streamed run.
    test:assertTrue(err.message().startsWith("Unable to obtain valid answer from the agent"),
            string `Unexpected message: ${err.message()}`);
    test:assertTrue(err.message().includes("malformed arguments"), string `Unexpected message: ${err.message()}`);
    anydata|readonly steps = err.detail()["steps"];
    test:assertTrue(steps is readonly & (ExecutionResult|ExecutionError|Error)[]);
    if steps is readonly & (ExecutionResult|ExecutionError|Error)[] {
        test:assertTrue(steps[0] is LlmInvalidGenerationError);
    }
}

@test:Config
function testStreamingMaxIterations() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Search forever"},
        model: new StreamingMockLLM(new NeverAnsweringMockLLM()),
        tools: [searchTool],
        maxIter: 2
    });
    stream<AgentEvent, Error?> events = check agent.run("Who?", "stream-max-iter-session", enableStreaming = true);
    var [collected, err] = collectEvents(events);
    test:assertTrue(err is MaxIterationExceededError);
    int toolCallCount = 0;
    foreach AgentEvent event in collected {
        if event is ToolCallEvent {
            toolCallCount += 1;
        }
    }
    test:assertEquals(toolCallCount, 2);
}

@test:Config
function testClosingStreamEarlyDoesNotWriteMemory() returns error? {
    Agent agent = check newWeatherAgent();
    string sessionId = "stream-close-session";
    stream<AgentEvent, Error?> events = check agent.run("Weather in Colombo?", sessionId, enableStreaming = true);
    record {|AgentEvent value;|}|Error? first = events.next();
    test:assertTrue(first is record {|AgentEvent value;|});
    check events.close();

    ChatMessage[] history = check agent.memory.get(sessionId);
    test:assertEquals(history.length(), 0);
    record {|AgentEvent value;|}|Error? afterClose = events.next();
    test:assertEquals(afterClose, ());
}

@test:Config
function testClosingUnstartedResumeStreamKeepsPendingApproval() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(new HitlMockLLM()),
        tools: [hitlRefundTool]
    });
    string sessionId = "stream-close-resume-session";
    string|Error paused = agent.run("Refund order ORD-1", sessionId);
    if paused !is ApprovalRequiredError {
        test:assertFail("Expected the run to pause for approval");
    }
    Resume resume = singleResume(paused, {outcome: APPROVE});
    stream<AgentEvent, Error?> resumed = check agent.run(resume, sessionId, enableStreaming = true);
    check resumed.close();

    // Nothing ran, so the pending approval was restored and can still be resumed.
    string|Error answer = agent.run(resume, sessionId);
    test:assertTrue(answer is string);
    if answer is string {
        test:assertTrue(answer.includes("Refunded 50.0 for ORD-1"), answer);
    }
}

isolated int countedToolCallCount = 0;

isolated function countedWeatherMock(string city) returns string {
    lock {
        countedToolCallCount += 1;
    }
    return string `31C and sunny in ${city}`;
}

isolated function getCountedToolCallCount() returns int {
    lock {
        return countedToolCallCount;
    }
}

@test:Config
function testToolCallEventIsYieldedBeforeTheToolRuns() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Weather Agent", instructions: "Answer weather questions using the tools"},
        model: new StreamingMockLLM(new WeatherMockLLM()),
        tools: [
            {name: "getWeather", description: "Gets the weather", parameters: streamWeatherTool.parameters,
                caller: countedWeatherMock},
            streamTimeTool
        ]
    });
    int callsBefore = getCountedToolCallCount();
    stream<AgentEvent, Error?> events = check agent.run("Weather in Colombo?", "stream-tool-order-session",
        enableStreaming = true);
    boolean sawToolCall = false;
    while !sawToolCall {
        record {|AgentEvent value;|}|Error? next = events.next();
        if next !is record {|AgentEvent value;|} {
            test:assertFail("Expected a ToolCallEvent before the stream ended");
        }
        sawToolCall = next.value is ToolCallEvent;
    }
    // The tool has not run yet when its call is announced, and closing the stream now means it never runs.
    test:assertEquals(getCountedToolCallCount(), callsBefore);
    check events.close();
    test:assertEquals(getCountedToolCallCount(), callsBefore);
}

@test:Config
function testResumedToolResultKeepsItsCycleNumber() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(new HitlMockLLM()),
        tools: [hitlRefundTool]
    });
    string sessionId = "stream-hitl-cycle-session";
    stream<AgentEvent, Error?> events = check agent.run("Refund order ORD-1", sessionId, enableStreaming = true);
    var [collected, err] = collectEvents(events);
    test:assertEquals(err, ());
    AgentEvent last = collected[collected.length() - 1];
    if last !is ApprovalRequiredEvent {
        test:assertFail("Expected the stream to end with an ApprovalRequiredEvent");
    }
    foreach AgentEvent event in collected {
        if event is ToolCallEvent {
            test:assertEquals(event.iteration, 1);
        }
    }

    Resume resume = {decisions: {[last.requests[0].id]: {outcome: APPROVE}}};
    stream<AgentEvent, Error?> resumed = check agent.run(resume, sessionId, enableStreaming = true);
    var [resumedEvents, resumeErr] = collectEvents(resumed);
    test:assertEquals(resumeErr, ());
    AgentEvent first = resumedEvents[0];
    if first !is ToolResultEvent {
        test:assertFail("Expected the resumed stream to start with the approved call's result");
    }
    // The approved call belongs to the cycle that proposed it, and the answer to the second model call.
    test:assertEquals(first.iteration, 1);
    foreach AgentEvent event in resumedEvents {
        if event is ContentDeltaEvent {
            test:assertEquals(event.iteration, 2);
        }
    }
}

// Panics when asked to stream, as a faulty custom provider might.
public isolated client class PanickingStreamMockLLM {
    *ModelProvider;

    isolated remote function chat(ChatMessage[]|ChatUserMessage messages, ChatCompletionFunctions[] tools = [],
            string? stop = ()) returns ChatAssistantMessage|Error {
        return error Error("chat not implemented in PanickingStreamMockLLM");
    }

    isolated remote function generate(Prompt prompt, typedesc<anydata> td = <>) returns td|Error = @java:Method {
        'class: "io.ballerina.lib.ai.MockGenerator"
    } external;

    isolated remote function chatAsStream(ChatMessage[]|ChatUserMessage messages,
            ChatCompletionFunctions[] tools = [], string? stop = ()) returns stream<ChatMessageChunk, Error?>|Error {
        panic error("provider exploded");
    }

    isolated remote function generateAsStream(Prompt prompt) returns stream<string, Error?>|Error {
        return error Error("generateAsStream not implemented");
    }
}

@test:Config
function testProviderPanicEndsTheStreamWithAnError() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Weather Agent", instructions: "Answer weather questions"},
        model: new PanickingStreamMockLLM(),
        tools: [streamWeatherTool]
    });
    string sessionId = "stream-panic-session";
    stream<AgentEvent, Error?> events = check agent.run("Weather?", sessionId, enableStreaming = true);
    var [_, err] = collectEvents(events);
    if err !is Error {
        test:assertFail("Expected the stream to end with an error");
    }
    test:assertTrue(err.message().startsWith("Unable to obtain valid answer from the agent"), err.message());
    error? cause = err.cause();
    test:assertTrue(cause is error && cause.message() == "provider exploded");
    test:assertEquals(events.next(), ());
    ChatMessage[] history = check agent.memory.get(sessionId);
    test:assertEquals(history.length(), 0);
}

@test:Config
function testSecondStreamedPauseOnASessionDoesNotReplaceTheFirst() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(new HitlMockLLM()),
        tools: [hitlRefundTool]
    });
    string sessionId = "stream-two-pauses-session";
    // Both streams pass the pending-approval guard, since neither has paused yet.
    stream<AgentEvent, Error?> first = check agent.run("Refund order ORD-1", sessionId, enableStreaming = true);
    stream<AgentEvent, Error?> second = check agent.run("Refund order ORD-1", sessionId, enableStreaming = true);

    var [firstEvents, firstErr] = collectEvents(first);
    test:assertEquals(firstErr, ());
    AgentEvent firstPause = firstEvents[firstEvents.length() - 1];
    if firstPause !is ApprovalRequiredEvent {
        test:assertFail("Expected the first stream to pause for approval");
    }

    var [_, secondErr] = collectEvents(second);
    if secondErr !is Error {
        test:assertFail("Expected the second stream to fail instead of replacing the first pause");
    }
    test:assertTrue(secondErr.message().includes("already awaiting human approval"), secondErr.message());

    // The first run's pending approval is intact.
    Resume resume = {decisions: {[firstPause.requests[0].id]: {outcome: APPROVE}}};
    string answer = check agent.run(resume, sessionId);
    test:assertTrue(answer.includes("Refunded 50.0 for ORD-1"), answer);
}

// Records the system message of each request. Proposes the gated refund first, and answers in plain text once
// the refund's result is in the history.
public isolated client class SystemPromptRecordingMockLLM {
    *ModelProvider;
    private string lastSystemPrompt = "";

    isolated remote function chat(ChatMessage[]|ChatUserMessage messages, ChatCompletionFunctions[] tools = [],
            string? stop = ()) returns ChatAssistantMessage|Error {
        ChatMessage[] msgs;
        if messages is ChatUserMessage {
            msgs = [messages];
        } else {
            msgs = messages;
        }
        ChatMessage firstMessage = msgs[0];
        if firstMessage is ChatSystemMessage {
            string|Prompt content = firstMessage.content;
            lock {
                self.lastSystemPrompt = content is string ? content : "";
            }
        }
        if msgs[msgs.length() - 1] is ChatFunctionMessage {
            return {role: ASSISTANT, content: "Refund done"};
        }
        return {
            role: ASSISTANT,
            toolCalls: [{name: "issueRefund", arguments: {"orderId": "ORD-1", "amount": 50}, id: "call-1"}]
        };
    }

    isolated function getLastSystemPrompt() returns string {
        lock {
            return self.lastSystemPrompt;
        }
    }

    isolated remote function generate(Prompt prompt, typedesc<anydata> td = <>) returns td|Error = @java:Method {
        'class: "io.ballerina.lib.ai.MockGenerator"
    } external;

    isolated remote function chatAsStream(ChatMessage[]|ChatUserMessage messages,
            ChatCompletionFunctions[] tools = [], string? stop = ()) returns stream<ChatMessageChunk, Error?>|Error {
        return error Error("chatAsStream not implemented in SystemPromptRecordingMockLLM");
    }

    isolated remote function generateAsStream(Prompt prompt) returns stream<string, Error?>|Error {
        return error Error("generateAsStream not implemented");
    }
}

@test:Config
function testStructuredRunResumedIntoAStreamDropsTheStructuredOutputInstruction() returns error? {
    SystemPromptRecordingMockLLM recorder = new;
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(recorder),
        tools: [hitlRefundTool]
    });
    string sessionId = "stream-structured-resume-session";
    int|Error paused = agent.run("Refund order ORD-1", sessionId);
    if paused !is ApprovalRequiredError {
        test:assertFail("Expected the run to pause for approval");
    }
    test:assertTrue(recorder.getLastSystemPrompt().includes(STRUCTURED_OUTPUT_TOOL));

    stream<string, Error?> text = check agent.run(singleResume(paused, {outcome: APPROVE}), sessionId,
        enableStreaming = true);
    var [answer, err] = collectText(text);
    test:assertEquals(err, ());
    test:assertEquals(answer, "Refund done");
    // The streamed resume offers no structured-output tool, so its prompt no longer asks for it.
    test:assertFalse(recorder.getLastSystemPrompt().includes(STRUCTURED_OUTPUT_TOOL));
}

// A checkpoint store whose writes can be made to fail, to exercise a failed restore of a claimed approval.
isolated class FailingPutCheckpointStore {
    *ShortTermMemoryStore;
    private final InMemoryShortTermMemoryStore inner;
    private boolean failPuts = false;

    isolated function init() returns MemoryError? {
        self.inner = check new InMemoryShortTermMemoryStore();
    }

    isolated function setFailPuts(boolean failPuts) {
        lock {
            self.failPuts = failPuts;
        }
    }

    public isolated function getChatSystemMessage(string key) returns ChatSystemMessage|MemoryError? =>
        self.inner.getChatSystemMessage(key);
    public isolated function getChatInteractiveMessages(string key) returns ChatInteractiveMessage[]|MemoryError =>
        self.inner.getChatInteractiveMessages(key);
    public isolated function getAll(string key)
            returns [ChatSystemMessage, ChatInteractiveMessage...]|ChatInteractiveMessage[]|MemoryError =>
        self.inner.getAll(key);
    public isolated function put(string key, ChatMessage|ChatMessage[] message) returns MemoryError? =>
        self.inner.put(key, message);
    public isolated function removeChatSystemMessage(string key) returns MemoryError? =>
        self.inner.removeChatSystemMessage(key);
    public isolated function removeChatInteractiveMessages(string key, int? count = ()) returns MemoryError? =>
        self.inner.removeChatInteractiveMessages(key, count);
    public isolated function removeAll(string key) returns MemoryError? => self.inner.removeAll(key);
    public isolated function isFull(string key) returns boolean|MemoryError => self.inner.isFull(key);
    public isolated function getCapacity() returns int => self.inner.getCapacity();

    public isolated function putCheckpoint(PendingApproval approval) returns Error? {
        lock {
            if self.failPuts {
                return error Error("checkpoint store unavailable");
            }
        }
        return self.inner.putCheckpoint(approval);
    }
    public isolated function getCheckpoint(string sessionId) returns PendingApproval?|Error =>
        self.inner.getCheckpoint(sessionId);
    public isolated function removeCheckpoint(string sessionId) returns Error? =>
        self.inner.removeCheckpoint(sessionId);
    public isolated function takeCheckpoint(string sessionId) returns PendingApproval?|Error =>
        self.inner.takeCheckpoint(sessionId);
}

@test:Config
function testClosingAResumeStreamReportsAFailedRestoreAndRetries() returns error? {
    FailingPutCheckpointStore store = check new;
    ShortTermMemory memory = check new (store = store);
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(new HitlMockLLM()),
        tools: [hitlRefundTool],
        memory
    });
    string sessionId = "stream-close-restore-session";
    string|Error paused = agent.run("Refund order ORD-1", sessionId);
    if paused !is ApprovalRequiredError {
        test:assertFail("Expected the run to pause for approval");
    }
    Resume resume = singleResume(paused, {outcome: APPROVE});
    stream<AgentEvent, Error?> resumed = check agent.run(resume, sessionId, enableStreaming = true);

    store.setFailPuts(true);
    Error? closeErr = resumed.close();
    test:assertTrue(closeErr is Error, "Expected close to report the failed restore");

    // Once the store recovers, closing again restores the approval, which can then be resumed.
    store.setFailPuts(false);
    check resumed.close();
    string answer = check agent.run(resume, sessionId);
    test:assertTrue(answer.includes("Refunded 50.0 for ORD-1"), answer);
}

// Streams the start of an answer, then stops at its token limit.
public isolated client class TruncatedAnswerStreamMockLLM {
    *ModelProvider;

    isolated remote function chat(ChatMessage[]|ChatUserMessage messages, ChatCompletionFunctions[] tools = [],
            string? stop = ()) returns ChatAssistantMessage|Error {
        return error Error("chat not implemented in TruncatedAnswerStreamMockLLM");
    }

    isolated remote function generate(Prompt prompt, typedesc<anydata> td = <>) returns td|Error = @java:Method {
        'class: "io.ballerina.lib.ai.MockGenerator"
    } external;

    isolated remote function chatAsStream(ChatMessage[]|ChatUserMessage messages,
            ChatCompletionFunctions[] tools = [], string? stop = ()) returns stream<ChatMessageChunk, Error?>|Error {
        ChatMessageChunk[] chunks = [
            {role: ASSISTANT, content: "The refund policy states that customers may"},
            {role: ASSISTANT, finishReason: LENGTH}
        ];
        return chunks.toStream();
    }

    isolated remote function generateAsStream(Prompt prompt) returns stream<string, Error?>|Error {
        return error Error("generateAsStream not implemented");
    }
}

@test:Config
function testTruncatedStreamedAnswerIsNotReportedAsComplete() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Support Agent", instructions: "Answer policy questions"},
        model: new TruncatedAnswerStreamMockLLM(),
        tools: [streamWeatherTool]
    });
    string sessionId = "stream-truncated-session";
    stream<AgentEvent, Error?> events = check agent.run("What is the refund policy?", sessionId,
        enableStreaming = true);
    var [collected, err] = collectEvents(events);
    if err !is Error {
        test:assertFail("Expected a cut-off answer to end the stream with an error");
    }
    anydata|readonly steps = err.detail()["steps"];
    if steps !is readonly & (ExecutionResult|ExecutionError|Error)[] {
        test:assertFail("Expected the error to carry the failed step");
    }
    test:assertTrue(steps[0] is LlmInvalidGenerationError);
    foreach AgentEvent event in collected {
        test:assertFalse(event is AgentCompletedEvent, "A cut-off answer must not complete the run");
    }
    // The cut-off text is not written to memory as the assistant's answer.
    ChatMessage[] history = check agent.memory.get(sessionId);
    foreach ChatMessage message in history {
        test:assertFalse(message is ChatAssistantMessage, "A cut-off answer must not be saved as the answer");
    }
}

// Says it will look things up and calls a tool that fails authorization.
public isolated client class AuthFailurePreludeMockLLM {
    *ModelProvider;

    isolated remote function chat(ChatMessage[]|ChatUserMessage messages, ChatCompletionFunctions[] tools = [],
            string? stop = ()) returns ChatAssistantMessage|Error => {
        role: ASSISTANT,
        content: STREAM_PRELUDE,
        toolCalls: [{name: "secureRefund", arguments: {"orderId": "ORD-2", "amount": 30}, id: "call-secure"}]
    };

    isolated remote function generate(Prompt prompt, typedesc<anydata> td = <>) returns td|Error = @java:Method {
        'class: "io.ballerina.lib.ai.MockGenerator"
    } external;

    isolated remote function chatAsStream(ChatMessage[]|ChatUserMessage messages,
            ChatCompletionFunctions[] tools = [], string? stop = ()) returns stream<ChatMessageChunk, Error?>|Error {
        return error Error("chatAsStream not implemented in AuthFailurePreludeMockLLM");
    }

    isolated remote function generateAsStream(Prompt prompt) returns stream<string, Error?>|Error {
        return error Error("generateAsStream not implemented");
    }
}

@test:Config
function testAuthorizationFailureMessageIsSeparatedFromEarlierText() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(new AuthFailurePreludeMockLLM()),
        tools: [hitlSecureRefundTool]
    });
    stream<string, Error?> text = check agent.run("Refund order ORD-2", "stream-auth-failure-text-session",
        enableStreaming = true);
    var [collected, err] = collectText(text);
    test:assertEquals(err, ());
    string expectedStart = STREAM_PRELUDE + CYCLE_TEXT_SEPARATOR;
    test:assertTrue(collected.startsWith(expectedStart), collected);
    test:assertTrue(collected.length() > expectedStart.length(), collected);
}

@test:Config
function testRejectedCallIsReportedAsAnErrorResult() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(new HitlMockLLM()),
        tools: [hitlRefundTool]
    });
    string sessionId = "stream-reject-result-session";
    string|Error paused = agent.run("Refund order ORD-1", sessionId);
    if paused !is ApprovalRequiredError {
        test:assertFail("Expected the run to pause for approval");
    }
    stream<AgentEvent, Error?> resumed = check agent.run(singleResume(paused, {outcome: REJECT}), sessionId,
        enableStreaming = true);
    var [events, err] = collectEvents(resumed);
    test:assertEquals(err, ());
    AgentEvent first = events[0];
    if first !is ToolResultEvent {
        test:assertFail("Expected the resumed stream to start with the rejected call's result");
    }
    test:assertEquals(first.name, "issueRefund");
    test:assertTrue(first.isError, "A rejected call must be reported as an error result");
    test:assertTrue(first.output.includes("rejected"), first.output);
}

@test:Config
function testClosingAnUnreadResumeKeepsAnotherRunsPendingApproval() returns error? {
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Handle refunds"},
        model: new StreamingMockLLM(new HitlMockLLM()),
        tools: [hitlRefundTool]
    });
    string sessionId = "stream-restore-conflict-session";
    string|Error pausedA = agent.run("Refund order ORD-1", sessionId);
    if pausedA !is ApprovalRequiredError {
        test:assertFail("Expected run A to pause for approval");
    }
    // Resuming A claims its pending approval; its stream is left unread.
    stream<AgentEvent, Error?> resumedA = check agent.run(singleResume(pausedA, {outcome: APPROVE}), sessionId,
        enableStreaming = true);

    // Run B finds no pending approval on the session, and pauses.
    string|Error pausedB = agent.run("Refund order ORD-1", sessionId);
    if pausedB !is ApprovalRequiredError {
        test:assertFail("Expected run B to pause for approval");
    }

    // Closing A's stream does not replace B's pending approval, and reports that A's was not restored.
    Error? closeErr = resumedA.close();
    test:assertTrue(closeErr is Error, "Expected close to report that A's pending approval was not restored");

    string answer = check agent.run(singleResume(pausedB, {outcome: APPROVE}), sessionId);
    test:assertTrue(answer.includes("Refunded 50.0 for ORD-1"), answer);
}

// Streams a scripted response per model call: `turns[n]` for the n-th call, counted by the assistant turns already in
// the history. `chat` answers with the same turn assembled, for comparing with a non-streamed run.
public isolated client class ScriptedStreamMockLLM {
    *ModelProvider;
    private final readonly & ChatMessageChunk[][] turns;
    private final decimal holdSeconds;

    isolated function init(ChatMessageChunk[][] turns, decimal holdSeconds = 0) {
        self.turns = turns.cloneReadOnly();
        self.holdSeconds = holdSeconds;
    }

    isolated remote function chat(ChatMessage[]|ChatUserMessage messages, ChatCompletionFunctions[] tools = [],
            string? stop = ()) returns ChatAssistantMessage|Error {
        string content = "";
        foreach ChatMessageChunk chunk in self.turnFor(messages) {
            content += chunk?.content ?: "";
        }
        return {role: ASSISTANT, content};
    }

    isolated remote function generate(Prompt prompt, typedesc<anydata> td = <>) returns td|Error = @java:Method {
        'class: "io.ballerina.lib.ai.MockGenerator"
    } external;

    isolated remote function chatAsStream(ChatMessage[]|ChatUserMessage messages,
            ChatCompletionFunctions[] tools = [], string? stop = ()) returns stream<ChatMessageChunk, Error?>|Error {
        return new stream<ChatMessageChunk, Error?>(new ScriptedChunks(self.turnFor(messages), self.holdSeconds));
    }

    isolated remote function generateAsStream(Prompt prompt) returns stream<string, Error?>|Error {
        return error Error("generateAsStream not implemented");
    }

    private isolated function turnFor(ChatMessage[]|ChatUserMessage messages) returns readonly & ChatMessageChunk[] {
        int assistantTurns = 0;
        if messages is ChatMessage[] {
            foreach ChatMessage message in messages {
                if message is ChatAssistantMessage {
                    assistantTurns += 1;
                }
            }
        }
        return self.turns[int:min(assistantTurns, self.turns.length() - 1)];
    }
}

// Yields its chunks, then waits `holdSeconds` before ending, as a model stream that is slow to finish.
class ScriptedChunks {
    private final readonly & ChatMessageChunk[] chunks;
    private final decimal holdSeconds;
    private int position = 0;

    isolated function init(readonly & ChatMessageChunk[] chunks, decimal holdSeconds) {
        self.chunks = chunks;
        self.holdSeconds = holdSeconds;
    }

    public isolated function next() returns record {|ChatMessageChunk value;|}|Error? {
        if self.position < self.chunks.length() {
            self.position += 1;
            return {value: self.chunks[self.position - 1]};
        }
        if self.holdSeconds > 0d {
            runtime:sleep(self.holdSeconds);
        }
        return ();
    }

    public isolated function close() returns Error? {
    }
}

function scriptedAgent(ChatMessageChunk[][] turns, decimal holdSeconds = 0) returns Agent|error => new ({
    systemPrompt: {role: "Test Agent", instructions: "Answer"},
    model: new ScriptedStreamMockLLM(turns, holdSeconds),
    tools: [streamWeatherTool, streamTimeTool]
});

// Reads a stream to its end, for a strand of its own.
function readRest(stream<AgentEvent, Error?> events) returns AgentEvent[] {
    var result = collectEvents(events);
    return result[0];
}

// `close()` from another strand while a read is blocked on the model abandons the run: the response still in
// progress is dropped, no completion is delivered and nothing is written to memory.
@test:Config
function testCloseFromAnotherStrandAbandonsTheRun() returns error? {
    Agent agent = check scriptedAgent([[{role: ASSISTANT, content: "Partial"}, {role: ASSISTANT, finishReason: STOP}]], 1);
    string sessionId = "stream-close-other-strand";
    stream<AgentEvent, Error?> events = check agent.run("hi", sessionId, enableStreaming = true);
    record {|AgentEvent value;|}|Error? first = events.next();
    test:assertTrue(first is record {|AgentEvent value;|});
    future<AgentEvent[]> reader = start readRest(events);
    runtime:sleep(0.2);
    check events.close();
    AgentEvent[] afterClose = check wait reader;
    foreach AgentEvent event in afterClose {
        test:assertFalse(event is AgentCompletedEvent, "A closed run must not complete");
    }
    ChatMessage[] history = check agent.memory.get(sessionId);
    test:assertEquals(history.length(), 0);
}

// An empty text-only answer is an empty answer, streamed or not.
@test:Config
function testEmptyAnswerIsAnEmptyAnswerWhenStreamed() returns error? {
    Agent agent = check scriptedAgent([[{role: ASSISTANT, content: ""}, {role: ASSISTANT, finishReason: STOP}]]);
    string answer = check agent.run("hi", "stream-empty-plain");
    test:assertEquals(answer, "");
    var [collected, err] = collectEvents(check agent.run("hi", "stream-empty", enableStreaming = true));
    test:assertEquals(err, ());
    AgentEvent last = collected[collected.length() - 1];
    if last !is AgentCompletedEvent {
        test:assertFail("Expected the run to complete");
    }
    test:assertEquals(last.answer, "");
}

// Two complete calls sent at the same index with different ids stay two calls, and empty ids or names on later
// fragments don't overwrite the ones already received.
@test:Config
function testToolCallsSharingAnIndexStaySeparate() returns error? {
    Agent agent = check scriptedAgent([
        [
            {role: ASSISTANT, toolCalls: [{index: 0, id: "call-a", name: "getWeather", arguments: "{\"city\":"}]},
            {role: ASSISTANT, toolCalls: [{index: 0, id: "", name: "", arguments: "\"Colombo\"}"}]},
            {role: ASSISTANT, toolCalls: [{index: 0, id: "call-b", name: "getTime", arguments: "{\"city\":\"Kandy\"}"}]},
            {role: ASSISTANT, finishReason: TOOL_CALLS}
        ],
        [{role: ASSISTANT, content: "Done"}, {role: ASSISTANT, finishReason: STOP}]
    ]);
    var [collected, err] = collectEvents(check agent.run("Weather and time?", "stream-shared-index",
        enableStreaming = true));
    test:assertEquals(err, ());
    ToolCallEvent[] calls = from AgentEvent event in collected where event is ToolCallEvent select event;
    test:assertEquals(calls.length(), 2);
    test:assertEquals([calls[0].name, calls[0].id, calls[0].arguments], ["getWeather", "call-a", {city: "Colombo"}]);
    test:assertEquals([calls[1].name, calls[1].id, calls[1].arguments], ["getTime", "call-b", {city: "Kandy"}]);
}

// Tool calls that stopped for a provider-specific reason may have incomplete arguments, so they aren't run.
@test:Config
function testToolCallsStoppedForAnOtherReasonAreNotRun() returns error? {
    Agent agent = check scriptedAgent([[
        {role: ASSISTANT, toolCalls: [{index: 0, id: "call-a", name: "getWeather"}]},
        {role: ASSISTANT, finishReason: OTHER}
    ]]);
    var [collected, err] = collectEvents(check agent.run("Weather?", "stream-other", enableStreaming = true));
    test:assertTrue(err is Error, "Expected the run to fail");
    foreach AgentEvent event in collected {
        test:assertFalse(event is ToolResultEvent, "The tool must not run");
    }
}

// A model stopped by its content filter ends the stream with an error, not an answer.
@test:Config
function testContentFilteredAnswerIsNotReportedAsComplete() returns error? {
    Agent agent = check scriptedAgent([[{role: ASSISTANT, content: "I can"}, {role: ASSISTANT, finishReason: CONTENT_FILTER}]]);
    var [collected, err] = collectEvents(check agent.run("hi", "stream-filtered", enableStreaming = true));
    test:assertTrue(err is Error, "Expected the run to fail");
    foreach AgentEvent event in collected {
        test:assertFalse(event is AgentCompletedEvent);
    }
}

// A chunk's reasoning is emitted before its text.
@test:Config
function testReasoningComesBeforeContent() returns error? {
    Agent agent = check scriptedAgent([[
        {role: ASSISTANT, reasoning: "Thinking.", content: "Hi"},
        {role: ASSISTANT, finishReason: STOP}
    ]]);
    var [collected, err] = collectEvents(check agent.run("hi", "stream-reasoning", enableStreaming = true));
    test:assertEquals(err, ());
    test:assertTrue(collected[0] is ReasoningDeltaEvent);
    test:assertTrue(collected[1] is ContentDeltaEvent);
}
