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

import ballerina/data.jsondata;
import ballerina/http;
import ballerina/test;

const int MOCK_CHAT_PORT = 9096;
const MOCK_CHAT_URL = "http://localhost:9096";

const MOCK_CHAT_TEXT_RESPONSE = "Hello! How can I help you today?";
const MOCK_CONTEXT_LENGTH_ERROR = "This model's maximum context length is 128000 tokens. However, your messages " +
    "resulted in 178766 tokens. Please reduce the length of the messages or functions.";
const MOCK_ECHO_TOOLS_PROMPT = "ECHO_TOOLS";
const MOCK_MALFORMED_ARGS_PROMPT = "MALFORMED_ARGS";

const MOCK_STREAM_TEXT_ID = "chatcmpl-text";
const MOCK_STREAM_TOOL_ID = "chatcmpl-tool";

const string TRIGGER_STREAM_ERROR = "trigger-stream-error";
const string TRIGGER_MALFORMED_CHUNK = "trigger-malformed-chunk";
const string TRIGGER_PROVIDER_ERROR = "trigger-provider-error";
const string TRIGGER_IMAGE_PROMPT = "trigger-image-prompt";
const MOCK_PROVIDER_ERROR_MESSAGE = "provider failed";
const MOCK_IMAGE_URL = "https://example.com/cat.png";
const string TRIGGER_ECHO_STREAM_REQUEST = "trigger-echo-stream-request";
const string TRIGGER_SINGLE_TOOL_CALL = "trigger-single-tool-call";

// Streams the SSE events collected in `events` one at a time and records whether it was closed.
// With `dropConnection`, returns an error once the events run out, as a dropped connection would.
class MockSseEventIterator {
    private final http:SseEvent[] events;
    private final boolean dropConnection;
    private int index = 0;
    private boolean closed = false;

    function init(http:SseEvent[] events, boolean dropConnection = false) {
        self.events = events;
        self.dropConnection = dropConnection;
    }

    public isolated function next() returns record {|http:SseEvent value;|}|error? {
        lock {
            if self.index >= self.events.length() {
                return self.dropConnection ? error("connection reset by peer") : ();
            }
            http:SseEvent event = self.events[self.index];
            self.index += 1;
            return {value: event};
        }
    }

    public isolated function close() returns error? {
        lock {
            self.closed = true;
        }
    }

    isolated function isClosed() returns boolean {
        lock {
            return self.closed;
        }
    }
}

// Splits `MOCK_CHAT_TEXT_RESPONSE` across two content deltas, then a finish chunk. The role-only
// opening delta, the keep-alive comment and the trailing usage-only event carry nothing for the
// caller and must not surface as chunks.
function mockTextStreamEvents() returns http:SseEvent[] => [
    {data: string `{"id":"${MOCK_STREAM_TEXT_ID}","choices":[{"index":0,"delta":{"role":"assistant","content":""}}]}`},
    {data: string `{"id":"${MOCK_STREAM_TEXT_ID}","choices":[{"index":0,"delta":{"content":"Hello! "}}]}`},
    {comment: "keep-alive"},
    {data: string `{"id":"${MOCK_STREAM_TEXT_ID}","choices":[{"index":0,"delta":{"content":"How can I help you today?"}}]}`},
    {data: string `{"id":"${MOCK_STREAM_TEXT_ID}","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":null}`},
    {
        data: string `{"id":"${MOCK_STREAM_TEXT_ID}","choices":[],` +
            string `"usage":{"prompt_tokens":5,"completion_tokens":10,"total_tokens":15}}`
    },
    {data: "[DONE]"}
];

// Wraps a `tool_calls` delta in a chunk of the tool-call stream.
function toolCallDelta(string toolCalls) returns http:SseEvent =>
    {data: string `{"id":"${MOCK_STREAM_TOOL_ID}","choices":[{"index":0,"delta":{"tool_calls":${toolCalls}}}]}`};

// Splits a `searchFunction({"query":"test"})` call's name and arguments across a few deltas, in the
// `tool_calls` format: the first fragment carries the call's `index`, `id`, `type` and `name`, and
// later fragments only the `index` and an `arguments` fragment.
function mockToolCallStreamEvents() returns http:SseEvent[] => [
    {data: string `{"id":"${MOCK_STREAM_TOOL_ID}","choices":[{"index":0,"delta":{"role":"assistant","content":null}}]}`},
    toolCallDelta(string `[{"index":0,"id":"call_search","type":"function","function":{"name":"searchFunction","arguments":""}}]`),
    toolCallDelta(string `[{"index":0,"function":{"arguments":"{\"query\":"}}]`),
    toolCallDelta(string `[{"index":0,"function":{"arguments":"\"test\"}"}}]`),
    {data: string `{"id":"${MOCK_STREAM_TOOL_ID}","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}`},
    {data: "[DONE]"}
];

// Streams two parallel calls, `searchFunction({"query":"test"})` and `getWeather({"city":"London"})`,
// with their fragments interleaved, after an Azure-style prompt-filter event that has no choices.
function mockParallelToolCallStreamEvents() returns http:SseEvent[] => [
    {data: string `{"id":"","choices":[],"prompt_filter_results":[{"prompt_index":0,"content_filter_results":{}}]}`},
    {data: string `{"id":"${MOCK_STREAM_TOOL_ID}","choices":[{"index":0,"delta":{"role":"assistant","content":null}}]}`},
    toolCallDelta(string `[{"index":0,"id":"call_search","type":"function","function":{"name":"searchFunction","arguments":""}}]`),
    toolCallDelta(string `[{"index":1,"id":"call_weather","type":"function","function":{"name":"getWeather","arguments":""}}]`),
    toolCallDelta(string `[{"index":0,"function":{"arguments":"{\"query\":"}}]`),
    toolCallDelta(string `[{"index":1,"function":{"arguments":"{\"city\":"}}]`),
    toolCallDelta(string `[{"index":1,"function":{"arguments":"\"London\"}"}}]`),
    toolCallDelta(string `[{"index":0,"function":{"arguments":"\"test\"}"}}]`),
    {data: string `{"id":"${MOCK_STREAM_TOOL_ID}","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}`},
    {data: "[DONE]"}
];

// Returns the URL of a local port that nothing listens on. A listener is bound to a free port and
// stopped again, so the port is known to be free instead of assumed to be.
function unreachableLocalUrl() returns string|error {
    foreach int port in 19190 ..< 19200 {
        http:Listener|error probe = new (port);
        if probe is error {
            continue;
        }
        if probe.'start() is error {
            continue;
        }
        check probe.immediateStop();
        return string `http://localhost:${port}`;
    }
    return error("No free local port found for the connection-failure test");
}

// Streams a single content chunk carrying a JSON summary of the request, so tests can check what was sent.
function mockEchoStreamEvents(json payload, string? product, string? usageContext) returns http:SseEvent[] {
    // Reading through the map gives `()` for an absent key; `hasTools` tells absent and null apart.
    map<json> request = payload is map<json> ? payload : {};
    json summary = {
        'stream: request["stream"],
        hasTools: request.hasKey("tools"),
        tools: request["tools"],
        functions: request["functions"],
        stop: request["stop"],
        temperature: request["temperature"],
        messages: request["messages"],
        product,
        usageContext
    };
    json chunk = {id: "chatcmpl-echo", choices: [{index: 0, delta: {content: summary.toJsonString()}, finish_reason: "stop"}]};
    return [{data: chunk.toJsonString()}, {data: "[DONE]"}];
}

// A well-formed content chunk followed by a payload that is not valid JSON.
function mockMalformedStreamEvents() returns http:SseEvent[] => [
    {data: string `{"id":"chatcmpl-bad","choices":[{"index":0,"delta":{"content":"partial"}}]}`},
    {data: "{not-json"},
    {data: "[DONE]"}
];

// A well-formed content chunk followed by a provider error payload that carries no choices.
function mockProviderErrorStreamEvents() returns http:SseEvent[] => [
    {data: string `{"id":"chatcmpl-err","choices":[{"index":0,"delta":{"content":"partial"}}]}`},
    {data: string `{"error":{"message":"${MOCK_PROVIDER_ERROR_MESSAGE}"}}`},
    {data: "[DONE]"}
];

// Mock intelligence service for Wso2ModelProvider tests.
// Echoes the request messages back as the content when the last message is a tool result, echoes the
// request `tools` or returns malformed tool call arguments for the matching prompts, returns parallel
// tool calls when the request contains `tools`, and otherwise returns a plain text response.
// When the request has `stream: true`, responds with SSE chunks instead of a single JSON body; a message
// containing `TRIGGER_STREAM_ERROR` makes the streaming path fail with a 500, one containing
// `TRIGGER_MALFORMED_CHUNK` streams an invalid chunk, and one containing `TRIGGER_PROVIDER_ERROR`
// streams a provider error payload. A message containing `TRIGGER_IMAGE_PROMPT` fails with a 500
// unless it also carries an image content part.
service on new http:Listener(MOCK_CHAT_PORT) {

    resource function post chat/completions(@http:Payload json payload, @http:Header string Authorization,
            @http:Header {name: "x-product"} string? product = (),
            @http:Header {name: "x-usage-context"} string? usageContext = ())
    returns json|stream<http:SseEvent, error?>|http:BadRequest|http:Unauthorized|http:InternalServerError|error {
        if Authorization == "Bearer context-overflow-token" {
            return <http:BadRequest>{
                body: {
                    'error: {
                        message: MOCK_CONTEXT_LENGTH_ERROR,
                        'type: "invalid_request_error",
                        param: "messages",
                        code: "context_length_exceeded"
                    }
                }
            };
        }
        if Authorization == "Bearer expired-token" {
            return <http:Unauthorized>{body: {code: "900901", description: "Invalid Credentials"}};
        }
        if Authorization != "Bearer test-token" {
            return error("invalid authorization token");
        }
        if payload.functions is json || payload.function_call is json {
            return error("legacy `functions` API must not be used");
        }
        json|error streamFlag = payload.'stream;
        if streamFlag is boolean && streamFlag {
            json|error streamMessages = payload.messages;
            string messagesText = streamMessages is json[] ? streamMessages.toString() : "";
            if messagesText.includes(TRIGGER_STREAM_ERROR) {
                return <http:InternalServerError>{body: {message: "simulated streaming failure"}};
            }
            if messagesText.includes(TRIGGER_IMAGE_PROMPT) && !messagesText.includes("\"image_url\"") {
                return <http:InternalServerError>{body: {message: "expected an image content part"}};
            }
            json|error streamTools = payload.tools;
            boolean hasTools = streamTools is json[] && streamTools.length() > 0;
            http:SseEvent[] events = messagesText.includes(TRIGGER_ECHO_STREAM_REQUEST)
                ? mockEchoStreamEvents(payload, product, usageContext)
                : messagesText.includes(TRIGGER_MALFORMED_CHUNK) ? mockMalformedStreamEvents()
                : messagesText.includes(TRIGGER_PROVIDER_ERROR) ? mockProviderErrorStreamEvents()
                : hasTools && messagesText.includes(TRIGGER_SINGLE_TOOL_CALL) ? mockToolCallStreamEvents()
                : hasTools ? mockParallelToolCallStreamEvents() : mockTextStreamEvents();
            return new stream<http:SseEvent, error?>(new MockSseEventIterator(events));
        }
        json[] messages = check payload.messages.ensureType();
        json lastMessage = messages.length() > 0 ? messages[messages.length() - 1] : ();
        if lastMessage is map<json> && lastMessage["role"] == "tool" {
            return getMockTextResponse(messages.toJsonString());
        }
        if lastMessage is map<json> && lastMessage["content"] == MOCK_ECHO_TOOLS_PROMPT {
            return getMockTextResponse((check payload.tools).toJsonString());
        }
        if lastMessage is map<json> && lastMessage["content"] == MOCK_MALFORMED_ARGS_PROMPT {
            return getMockToolCallsResponse([
                {id: "call_bad", 'type: "function", 'function: {name: "searchFunction", arguments: "{not json"}}
            ]);
        }
        json|error tools = payload.tools;
        if tools is json[] && tools.length() > 0 {
            foreach json tool in tools {
                if check tool.'type != "function" || check tool.'function.name !is string {
                    return error("invalid tool definition: " + tool.toJsonString());
                }
            }
            return getMockToolCallsResponse([
                {
                    id: "call_search",
                    'type: "function",
                    'function: {name: "searchFunction", arguments: "{\"query\":\"test\"}"}
                },
                {
                    id: "call_weather",
                    'type: "function",
                    'function: {name: "getWeather", arguments: "{\"city\":\"London\"}"}
                }
            ]);
        }
        return getMockTextResponse(MOCK_CHAT_TEXT_RESPONSE);
    }
}

isolated function getMockToolCallsResponse(json[] toolCalls) returns json => {
    id: "resp-tool-calls",
    'object: "chat.completion",
    created: 1700000000,
    model: "gpt-4o-mini",
    choices: [
        {
            index: 0,
            message: {
                role: "assistant",
                content: (),
                tool_calls: toolCalls
            },
            finish_reason: "tool_calls"
        }
    ]
};

isolated function getMockTextResponse(string content) returns json => {
    id: "resp-text",
    'object: "chat.completion",
    created: 1700000000,
    model: "gpt-4o-mini",
    choices: [
        {
            index: 0,
            message: {
                role: "assistant",
                content
            },
            finish_reason: "stop"
        }
    ]
};

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatWithUserMessage() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatAssistantMessage response = check provider->chat({role: USER, content: "Hello"}, []);
    test:assertEquals(response.role, ASSISTANT);
    test:assertEquals(response.content, MOCK_CHAT_TEXT_RESPONSE);
    test:assertTrue(response.toolCalls is (), "Expected no tool calls for plain text response");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatWithoutTools() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatAssistantMessage response = check provider->chat({role: USER, content: "Hello"});
    test:assertEquals(response.role, ASSISTANT);
    test:assertEquals(response.content, MOCK_CHAT_TEXT_RESPONSE);
    test:assertTrue(response.toolCalls is (), "Expected no tool calls when no tools are given");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatWithMultipleMessages() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatMessage[] messages = [
        {role: SYSTEM, content: "You are a helpful assistant."},
        {role: USER, content: "Hello"}
    ];
    ChatAssistantMessage response = check provider->chat(messages, []);
    test:assertEquals(response.role, ASSISTANT);
    test:assertEquals(response.content, MOCK_CHAT_TEXT_RESPONSE);
    test:assertTrue(response.toolCalls is (), "Expected no tool calls");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatWithCustomTemperature() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token", temperature = 0.2d);
    ChatAssistantMessage response = check provider->chat({role: USER, content: "Hello"}, []);
    test:assertEquals(response.role, ASSISTANT);
    test:assertEquals(response.content, MOCK_CHAT_TEXT_RESPONSE);
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatWithTools() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatCompletionFunctions[] tools = [
        {
            name: "searchFunction",
            description: "Search for information",
            parameters: {
                'type: "object",
                properties: {query: {'type: "string"}}
            }
        }
    ];
    ChatAssistantMessage response = check provider->chat({role: USER, content: "Search for test"}, tools);
    test:assertEquals(response.role, ASSISTANT);
    FunctionCall[]? toolCalls = response.toolCalls;
    if toolCalls is () || toolCalls.length() == 0 {
        test:assertFail("Expected tool calls in the response");
    }
    test:assertEquals(toolCalls[0].name, "searchFunction");
    map<json>? args = toolCalls[0].arguments;
    if args is () {
        test:assertFail("Expected arguments in tool call");
    }
    test:assertEquals(args["query"], "test");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatErrorIncludesProviderMessage() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "context-overflow-token");
    ChatAssistantMessage|Error response = provider->chat({role: USER, content: "Hello"}, []);
    if response !is LlmConnectionError {
        test:assertFail("Expected an LlmConnectionError");
    }
    test:assertEquals(response.message(), "Error while connecting to the model: " + MOCK_CONTEXT_LENGTH_ERROR);
    test:assertTrue(response.cause() is http:ApplicationResponseError);
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatWithParallelToolCalls() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatCompletionFunctions[] tools = [
        {
            name: "searchFunction",
            description: "Search for information",
            parameters: {'type: "object", properties: {query: {'type: "string"}}}
        },
        {
            name: "getWeather",
            description: "Get the weather for a city",
            parameters: {'type: "object", properties: {city: {'type: "string"}}}
        }
    ];
    ChatAssistantMessage response = check provider->chat(
        {role: USER, content: "Search for test and get the weather in London"}, tools);
    FunctionCall[]? toolCalls = response.toolCalls;
    if toolCalls is () {
        test:assertFail("Expected tool calls in the response");
    }
    test:assertEquals(toolCalls, [
        {name: "searchFunction", arguments: {query: "test"}, id: "call_search"},
        {name: "getWeather", arguments: {city: "London"}, id: "call_weather"}
    ]);
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatErrorIncludesNonOpenAiErrorBody() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "expired-token");
    ChatAssistantMessage|Error response = provider->chat({role: USER, content: "Hello"}, []);
    if response !is LlmConnectionError {
        test:assertFail("Expected an LlmConnectionError");
    }
    test:assertEquals(response.message(),
        "Error while connecting to the model: {\"code\":\"900901\", \"description\":\"Invalid Credentials\"}");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testAgentRunErrorSurfacesModelError() returns error? {
    Wso2ModelProvider model = check new (MOCK_CHAT_URL, "context-overflow-token");
    Agent agent = check new ({
        systemPrompt: {role: "Test Agent", instructions: "Answer the questions"},
        model,
        tools: []
    });
    string|Error result = agent.run("Hello");
    if result is string {
        test:assertFail("Expected the agent run to fail");
    }
    test:assertEquals(result.message(), "Unable to obtain valid answer from the agent: " +
        "Error while connecting to the model: " + MOCK_CONTEXT_LENGTH_ERROR);
    test:assertTrue(result.cause() is LlmConnectionError);
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatMapsParallelToolCallHistory() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatMessage[] messages = [
        {role: USER, content: "Search for test and get the weather in London"},
        {
            role: ASSISTANT,
            toolCalls: [
                {name: "searchFunction", arguments: {query: "test"}, id: "call_search"},
                {name: "getWeather", arguments: {city: "London"}, id: "call_weather"}
            ]
        },
        {role: FUNCTION, name: "searchFunction", content: "search result", id: "call_search"},
        {role: FUNCTION, name: "getWeather", content: "sunny", id: "call_weather"}
    ];
    ChatAssistantMessage response = check provider->chat(messages, []);
    string? content = response.content;
    if content is () {
        test:assertFail("Expected the mock to echo the request messages");
    }
    json[] sentMessages = check (check content.fromJsonString()).ensureType();
    test:assertEquals(sentMessages.length(), 4);
    test:assertEquals(sentMessages[1], {
        role: "assistant",
        tool_calls: [
            {
                id: "call_search",
                'type: "function",
                'function: {name: "searchFunction", arguments: "{\"query\":\"test\"}"}
            },
            {
                id: "call_weather",
                'type: "function",
                'function: {name: "getWeather", arguments: "{\"city\":\"London\"}"}
            }
        ]
    });
    test:assertEquals(sentMessages[2], {role: "tool", tool_call_id: "call_search", content: "search result"});
    test:assertEquals(sentMessages[3], {role: "tool", tool_call_id: "call_weather", content: "sunny"});
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatUsesUniqueFallbackIdsWhenIdsAreMissing() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatMessage[] messages = [
        {role: USER, content: "Search for test and examples"},
        {
            role: ASSISTANT,
            toolCalls: [
                {name: "searchFunction", arguments: {query: "test"}},
                {name: "searchFunction", arguments: {query: "examples"}}
            ]
        },
        {role: FUNCTION, name: "searchFunction", content: "test result"},
        {role: FUNCTION, name: "searchFunction", content: "example result"}
    ];
    ChatAssistantMessage response = check provider->chat(messages, []);
    string? content = response.content;
    if content is () {
        test:assertFail("Expected the mock to echo the request messages");
    }
    json[] sentMessages = check (check content.fromJsonString()).ensureType();
    test:assertEquals(sentMessages[1], {
        role: "assistant",
        tool_calls: [
            {
                id: "searchFunction-0",
                'type: "function",
                'function: {name: "searchFunction", arguments: "{\"query\":\"test\"}"}
            },
            {
                id: "searchFunction-1",
                'type: "function",
                'function: {name: "searchFunction", arguments: "{\"query\":\"examples\"}"}
            }
        ]
    });
    test:assertEquals(sentMessages[2], {role: "tool", tool_call_id: "searchFunction-0", content: "test result"});
    test:assertEquals(sentMessages[3], {role: "tool", tool_call_id: "searchFunction-1", content: "example result"});
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatSendsToolsInToolsApiFormat() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatCompletionFunctions[] tools = [
        {
            name: "searchFunction",
            description: "Search for information",
            parameters: {'type: "object", properties: {query: {'type: "string"}}}
        },
        {name: "getTime", description: "Get the current time"}
    ];
    ChatAssistantMessage response = check provider->chat({role: USER, content: MOCK_ECHO_TOOLS_PROMPT}, tools);
    string? content = response.content;
    if content is () {
        test:assertFail("Expected the mock to echo the request tools");
    }
    test:assertEquals(check content.fromJsonString(), [
        {
            'type: "function",
            'function: {
                name: "searchFunction",
                description: "Search for information",
                parameters: {'type: "object", properties: {query: {'type: "string"}}}
            }
        },
        {
            'type: "function",
            'function: {
                name: "getTime",
                description: "Get the current time",
                parameters: {'type: "object", properties: {}}
            }
        }
    ]);
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatWithMalformedToolCallArguments() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatCompletionFunctions[] tools = [
        {name: "searchFunction", description: "Search for information"}
    ];
    ChatAssistantMessage|Error response = provider->chat({role: USER, content: MOCK_MALFORMED_ARGS_PROMPT}, tools);
    if response is ChatAssistantMessage {
        test:assertFail("Expected an error for malformed tool call arguments");
    }
    test:assertTrue(response is LlmError);
    test:assertEquals(response.message(), "Invalid or malformed arguments received in function call response.");
}

const int MOCK_AGENT_CHAT_PORT = 9086;
const MOCK_AGENT_CHAT_URL = "http://localhost:9086";

// Mock intelligence service that drives an agent through the scenario in
// https://github.com/wso2/product-integrator/issues/2802. The first turn proposes three parallel tool
// calls; once tool results are present, it answers with each `tool_call_id` and its result, after
// checking that every tool result responds to a tool call the assistant made.
service on new http:Listener(MOCK_AGENT_CHAT_PORT) {

    resource function post chat/completions(@http:Payload json payload) returns json|error {
        if payload.functions is json || payload.function_call is json {
            return error("legacy `functions` API must not be used");
        }
        json[] messages = check payload.messages.ensureType();
        string[] toolCallIds = [];
        string[] toolResults = [];
        foreach json message in messages {
            if message !is map<json> {
                continue;
            }
            json toolCalls = message["tool_calls"];
            if message["role"] == "assistant" && toolCalls is json[] {
                foreach json toolCall in toolCalls {
                    string toolCallId = check toolCall.id.ensureType();
                    toolCallIds.push(toolCallId);
                }
            }
            if message["role"] == "tool" {
                string toolCallId = check message.tool_call_id.ensureType();
                string content = check message.content.ensureType();
                if toolCallIds.indexOf(toolCallId) is () {
                    return error("tool result for unknown tool call: " + toolCallId);
                }
                toolResults.push(string `${toolCallId}=${content}`);
            }
        }
        if toolResults.length() > 0 {
            return getMockTextResponse(string:'join("\n", ...toolResults));
        }
        return getMockToolCallsResponse([
            {
                id: "call_delete",
                'type: "function",
                'function: {name: "deleteFile", arguments: "{\"path\":\"/tmp/old-report.txt\"}"}
            },
            {
                id: "call_alice",
                'type: "function",
                'function: {name: "transferFunds", arguments: "{\"amount\":5000,\"recipient\":\"Alice\"}"}
            },
            {
                id: "call_bob",
                'type: "function",
                'function: {name: "transferFunds", arguments: "{\"amount\":50,\"recipient\":\"Bob\"}"}
            }
        ]);
    }
}

isolated function deleteFileMock(string path) returns string => string `File ${path} deleted.`;

isolated function transferFundsMock(decimal amount, string recipient) returns string =>
    string `Transferred ${amount} to ${recipient}.`;

isolated function transferNeedsApproval(decimal amount, string recipient) returns boolean {
    _ = recipient;
    return amount > 1000d;
}

function newWso2ModelProviderHitlAgent() returns Agent|error =>
    new ({
        systemPrompt: {role: "Operations Assistant", instructions: "Run the requested operations."},
        model: check new Wso2ModelProvider(MOCK_AGENT_CHAT_URL, "test-token"),
        tools: [
            {
                name: "deleteFile",
                description: "Deletes the file at the given path.",
                parameters: {properties: {path: {'type: STRING}}},
                caller: deleteFileMock,
                requiresApproval: true
            },
            {
                name: "transferFunds",
                description: "Transfers the given amount of money to a recipient.",
                parameters: {properties: {amount: {'type: NUMBER}, recipient: {'type: STRING}}},
                caller: transferFundsMock,
                requiresApproval: transferNeedsApproval
            }
        ]
    });

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderAgentSurfacesParallelGatedCallsTogether() returns error? {
    Agent agent = check newWso2ModelProviderHitlAgent();
    string sessionId = "wso2-provider-parallel-hitl-session";
    string|Error result = agent.run(
        "Delete the file /tmp/old-report.txt, transfer 5000 to Alice, and transfer 50 to Bob.", sessionId);
    if result !is ApprovalRequiredError {
        test:assertFail("Expected an approval pause, found: " + (result is Error ? result.message() : result));
    }

    // Both gated calls from the single model response are surfaced together in one pause.
    ApprovalRequest[] requests = result.detail().requests;
    test:assertEquals(requests.length(), 2);
    test:assertEquals(requests[0].toolName, "deleteFile");
    test:assertEquals(requests[0].arguments, {path: "/tmp/old-report.txt"});
    test:assertEquals(requests[0].toolCallId, "call_delete");
    test:assertEquals(requests[0].batchIndex, 0);
    test:assertEquals(requests[1].toolName, "transferFunds");
    test:assertEquals(requests[1].arguments, {amount: 5000, recipient: "Alice"});
    test:assertEquals(requests[1].toolCallId, "call_alice");
    test:assertEquals(requests[1].batchIndex, 1);

    map<HumanDecision> & readonly decisions = {
        [requests[0].id]: {outcome: APPROVE},
        [requests[1].id]: {outcome: REJECT, reason: "Amount exceeds the daily limit."}
    };
    string|Error resumed = agent.run(<Resume>{decisions}, sessionId);
    if resumed !is string {
        test:assertFail("Expected a final answer, found: " + resumed.message());
    }
    // Every result is sent back against the id of the tool call it responds to. The batch runs in
    // parallel, so results are keyed by id rather than read in batch order.
    map<string> results = {};
    foreach string line in re `\n`.split(resumed) {
        string[] parts = re `=`.split(line);
        results[parts[0]] = line.substring(parts[0].length() + 1);
    }
    test:assertEquals(results.keys().sort(), ["call_alice", "call_bob", "call_delete"]);
    test:assertEquals(results["call_delete"], "File /tmp/old-report.txt deleted.");
    string aliceResult = results.get("call_alice");
    test:assertTrue(aliceResult.includes("rejected"), aliceResult);
    test:assertTrue(aliceResult.includes("Amount exceeds the daily limit."), aliceResult);
    string bobResult = results.get("call_bob");
    test:assertTrue(bobResult.startsWith("Transferred 50"), bobResult);
    test:assertTrue(bobResult.endsWith("to Bob."), bobResult);
}

// A chunk stream source over a fixed list of chunks that records whether it was closed.
class TrackingChunkIterator {
    private final ChatMessageChunk[] chunks;
    private int index = 0;
    private boolean closed = false;

    function init(ChatMessageChunk[] chunks) {
        self.chunks = chunks;
    }

    public isolated function next() returns record {|ChatMessageChunk value;|}? {
        lock {
            if self.index >= self.chunks.length() {
                return ();
            }
            ChatMessageChunk chunk = self.chunks[self.index];
            self.index += 1;
            return {value: chunk};
        }
    }

    public isolated function close() returns Error? {
        lock {
            self.closed = true;
        }
    }

    isolated function isClosed() returns boolean {
        lock {
            return self.closed;
        }
    }
}

// Opens a chunk stream over `sseSource` the same way `chatAsStream` does after the SSE connection opens.
// The output is recorded by default, as it is when tracing is enabled, so tests can check it.
function newChunkStream(MockSseEventIterator sseSource, boolean recordOutput = true)
        returns [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] {
    Wso2ChatStreamIterator iterator = new (new stream<http:SseEvent, error?>(sseSource),
        observe:createChatSpan(WSO2_DEFAULT_MODEL), recordOutput);
    return [new stream<ChatMessageChunk, Error?>(iterator), iterator];
}

function collectChunks(stream<ChatMessageChunk, Error?> chunkStream) returns ChatMessageChunk[]|Error {
    return from ChatMessageChunk chunk in chunkStream
        select chunk;
}

function searchTools() returns ChatCompletionFunctions[] => [
    {
        name: "searchFunction",
        description: "Search for information",
        parameters: {
            'type: "object",
            properties: {query: {'type: "string"}}
        }
    }
];

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatAsStreamWithUserMessage() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    stream<ChatMessageChunk, Error?> chunkStream = check provider->chatAsStream({role: USER, content: "Hello"}, []);
    ChatMessageChunk[] chunks = check collectChunks(chunkStream);

    // The role-only opening delta, the keep-alive comment and the usage-only event are skipped.
    test:assertEquals(chunks.length(), 3);
    string content = "";
    foreach ChatMessageChunk chunk in chunks {
        test:assertEquals(chunk.role, ASSISTANT);
        test:assertEquals(chunk.id, MOCK_STREAM_TEXT_ID);
        test:assertTrue(chunk?.toolCalls is (), "Expected no tool calls in a text stream");
        test:assertTrue(chunk?.reasoning is (), "Expected no reasoning in a WSO2 stream");
        content += chunk?.content ?: "";
    }
    test:assertEquals(content, MOCK_CHAT_TEXT_RESPONSE);
    test:assertEquals(chunks[0]?.content, "Hello! ");
    test:assertEquals(chunks[0]?.finishReason, ());
    test:assertEquals(chunks[2]?.content, ());
    test:assertEquals(chunks[2]?.finishReason, STOP);
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatAsStreamWithTools() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    stream<ChatMessageChunk, Error?> chunkStream =
        check provider->chatAsStream({role: USER, content: "Search for test " + TRIGGER_SINGLE_TOOL_CALL}, searchTools());
    ChatMessageChunk[] chunks = check collectChunks(chunkStream);

    // The role-only opening delta is skipped; three tool-call fragments and a finish chunk remain.
    test:assertEquals(chunks.length(), 4);
    ToolCallChunk[] fragments = [];
    foreach ChatMessageChunk chunk in chunks {
        test:assertEquals(chunk.role, ASSISTANT);
        test:assertEquals(chunk.id, MOCK_STREAM_TOOL_ID);
        test:assertEquals(chunk?.content, ());
        ToolCallChunk[]? toolCalls = chunk?.toolCalls;
        if toolCalls is ToolCallChunk[] {
            fragments.push(...toolCalls);
        }
    }
    test:assertEquals(fragments.length(), 3);

    // `id` and `name` are sent only on the first fragment; `arguments` are passed through as raw fragments.
    ToolCallChunk expectedFirst = {index: 0, id: "call_search", name: "searchFunction", arguments: ""};
    test:assertEquals(fragments[0], expectedFirst);
    ToolCallChunk expectedSecond = {index: 0, arguments: "{\"query\":"};
    test:assertEquals(fragments[1], expectedSecond);
    ToolCallChunk expectedThird = {index: 0, arguments: "\"test\"}"};
    test:assertEquals(fragments[2], expectedThird);

    string arguments = "";
    foreach ToolCallChunk fragment in fragments {
        arguments += fragment.arguments ?: "";
    }
    map<json> parsedArguments = check arguments.fromJsonStringWithType();
    test:assertEquals(parsedArguments["query"], "test");

    test:assertEquals(chunks[3]?.toolCalls, ());
    test:assertEquals(chunks[3]?.finishReason, TOOL_CALLS);
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2FinishReasonMapping() {
    test:assertEquals(mapWso2FinishReason("stop"), STOP);
    test:assertEquals(mapWso2FinishReason("length"), LENGTH);
    test:assertEquals(mapWso2FinishReason("tool_calls"), TOOL_CALLS);
    test:assertEquals(mapWso2FinishReason("function_call"), TOOL_CALLS);
    test:assertEquals(mapWso2FinishReason("content_filter"), CONTENT_FILTER);
    test:assertEquals(mapWso2FinishReason("some_new_reason"), OTHER);
    test:assertEquals(mapWso2FinishReason(()), ());
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2StreamChunkMapping() {
    // Events that carry nothing for the caller are skipped.
    test:assertEquals(mapWso2StreamChunk({id: "c1"}), ());
    test:assertEquals(mapWso2StreamChunk({id: "c1", choices: []}), ());
    test:assertEquals(mapWso2StreamChunk({id: "c1", choices: [{index: 0, delta: {"role": "assistant"}}]}), ());
    test:assertEquals(mapWso2StreamChunk({id: "c1", choices: [{index: 0, delta: {content: ""}}]}), ());

    // An unknown finish reason maps to `OTHER`, so the final chunk still reaches the caller.
    ChatMessageChunk expectedOther = {id: "c1", role: ASSISTANT, finishReason: OTHER};
    test:assertEquals(mapWso2StreamChunk({id: "c1", choices: [{index: 0, delta: {}, finishReason: "new_reason"}]}),
            expectedOther);
    ChatMessageChunk expectedContent = {role: ASSISTANT, content: "Hi", finishReason: OTHER};
    test:assertEquals(mapWso2StreamChunk({choices: [{delta: {content: "Hi"}, finishReason: "new_reason"}]}),
            expectedContent);

    ChatMessageChunk expectedLength = {id: "c1", role: ASSISTANT, finishReason: LENGTH};
    test:assertEquals(mapWso2StreamChunk({id: "c1", choices: [{index: 0, delta: {}, finishReason: "length"}]}),
            expectedLength);
    ChatMessageChunk expectedFiltered = {id: "c1", role: ASSISTANT, finishReason: CONTENT_FILTER};
    test:assertEquals(
            mapWso2StreamChunk({id: "c1", choices: [{index: 0, delta: {}, finishReason: "content_filter"}]}),
            expectedFiltered);
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatAsStreamHttpError() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    stream<ChatMessageChunk, Error?>|Error result =
        provider->chatAsStream({role: USER, content: TRIGGER_STREAM_ERROR}, []);
    test:assertTrue(result is LlmConnectionError, "Expected an `LlmConnectionError` for an HTTP error response");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatAsStreamConnectionFailure() returns error? {
    Wso2ModelProvider provider = check new (check unreachableLocalUrl(), "test-token");
    stream<ChatMessageChunk, Error?>|Error result = provider->chatAsStream({role: USER, content: "Hello"}, []);
    test:assertTrue(result is LlmConnectionError, "Expected an `LlmConnectionError` when the model is unreachable");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatAsStreamMalformedChunk() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    stream<ChatMessageChunk, Error?> chunkStream =
        check provider->chatAsStream({role: USER, content: TRIGGER_MALFORMED_CHUNK}, []);

    record {|ChatMessageChunk value;|}|Error? first = chunkStream.next();
    if first !is record {|ChatMessageChunk value;|} {
        test:assertFail("Expected the well-formed chunk before the malformed one");
    }
    test:assertEquals(first.value?.content, "partial");

    record {|ChatMessageChunk value;|}|Error? second = chunkStream.next();
    test:assertTrue(second is LlmInvalidResponseError, "Expected an `LlmInvalidResponseError` for a malformed chunk");
    test:assertTrue(chunkStream.next() is (), "Expected the stream to end after an error");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatAsStreamProviderError() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    stream<ChatMessageChunk, Error?> chunkStream =
        check provider->chatAsStream({role: USER, content: TRIGGER_PROVIDER_ERROR}, []);

    record {|ChatMessageChunk value;|}|Error? first = chunkStream.next();
    if first !is record {|ChatMessageChunk value;|} {
        test:assertFail("Expected the well-formed chunk before the provider error");
    }
    test:assertEquals(first.value?.content, "partial");

    record {|ChatMessageChunk value;|}|Error? second = chunkStream.next();
    if second !is LlmInvalidResponseError {
        test:assertFail("Expected an `LlmInvalidResponseError` for a provider error payload");
    }
    test:assertEquals(second.message(), MOCK_PROVIDER_ERROR_MESSAGE);
    test:assertTrue(chunkStream.next() is (), "Expected the stream to end after an error");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderChatAsStreamCloseAfterDone() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    stream<ChatMessageChunk, Error?> chunkStream = check provider->chatAsStream({role: USER, content: "Hello"}, []);
    _ = check collectChunks(chunkStream);
    // The SSE stream is already closed on `[DONE]`; closing again must be a no-op.
    check chunkStream.close();
    check chunkStream.close();
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderGenerateAsStream() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    stream<string, Error?> textStream = check provider->generateAsStream(`Hello`);
    string[] fragments = check from string fragment in textStream
        select fragment;
    // Only the content fragments surface; the role-only, finish-only and usage-only events do not.
    test:assertEquals(fragments, ["Hello! ", "How can I help you today?"]);
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderGenerateAsStreamHttpError() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    stream<string, Error?>|Error result = provider->generateAsStream(`Please ${TRIGGER_STREAM_ERROR}`);
    test:assertTrue(result is LlmConnectionError, "Expected an `LlmConnectionError` for an HTTP error response");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testGenerateAsStreamYieldsOnlyContent() returns error? {
    ChatMessageChunk[] mixedChunks = [
        {role: ASSISTANT, reasoning: "Thinking about a greeting."},
        {role: ASSISTANT, content: "Hello"},
        {role: ASSISTANT, content: ""},
        {role: ASSISTANT, toolCalls: [{index: 0, id: "call-1", name: "searchFunction", arguments: "{}"}]},
        {role: ASSISTANT, content: " there"},
        {role: ASSISTANT, finishReason: STOP}
    ];
    stream<ChatMessageChunk, Error?> chunkStream = new (new TrackingChunkIterator(mixedChunks.clone()));
    stream<string, Error?> textStream = new (new TextContentIterator(chunkStream));
    string[] fragments = check from string fragment in textStream
        select fragment;
    test:assertEquals(fragments, ["Hello", " there"]);

    // Closing the text stream early closes the underlying chunk stream.
    TrackingChunkIterator earlySource = new (mixedChunks.clone());
    stream<ChatMessageChunk, Error?> earlyChunkStream = new (earlySource);
    stream<string, Error?> earlyTextStream = new (new TextContentIterator(earlyChunkStream));
    record {|string value;|}|Error? first = earlyTextStream.next();
    if first !is record {|string value;|} {
        test:assertFail("Expected a text fragment");
    }
    test:assertEquals(first.value, "Hello");
    check earlyTextStream.close();
    test:assertTrue(earlySource.isClosed(), "Expected closing the text stream to close the chunk stream");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ChatStreamEarlyClose() returns error? {
    MockSseEventIterator sseSource = new (mockTextStreamEvents());
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [chunkStream, iterator] = newChunkStream(sseSource);

    record {|ChatMessageChunk value;|}|Error? first = chunkStream.next();
    if first !is record {|ChatMessageChunk value;|} {
        test:assertFail("Expected a chunk before closing the stream");
    }
    test:assertEquals(first.value?.content, "Hello! ");

    check chunkStream.close();
    test:assertTrue(sseSource.isClosed(), "Expected closing the stream to close the SSE stream");
    test:assertTrue(chunkStream.next() is (), "Expected no more chunks after the stream is closed");
    // Only the output received before the early close is recorded.
    test:assertEquals(iterator.outputMessage(), {role: ASSISTANT, content: "Hello! ", toolCalls: ()});
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ChatStreamWithoutDone() returns error? {
    // A stream that ends after a finish reason but without `[DONE]` completes normally.
    http:SseEvent[] finishedEvents = mockTextStreamEvents();
    _ = finishedEvents.pop();
    MockSseEventIterator finishedSource = new (finishedEvents);
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [finishedStream, _] = newChunkStream(finishedSource);
    ChatMessageChunk[] chunks = check collectChunks(finishedStream);
    test:assertEquals(chunks.length(), 3);
    test:assertTrue(finishedSource.isClosed(), "Expected the SSE stream to be closed when it runs out");

    // A stream that ends with neither `[DONE]` nor a finish reason was cut off.
    MockSseEventIterator cutOffSource = new ([
        {data: string `{"id":"chatcmpl-cut","choices":[{"index":0,"delta":{"content":"partial"}}]}`}
    ]);
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [cutOffStream, _] = newChunkStream(cutOffSource);
    record {|ChatMessageChunk value;|}|Error? first = cutOffStream.next();
    if first !is record {|ChatMessageChunk value;|} {
        test:assertFail("Expected the chunk received before the stream was cut off");
    }
    test:assertEquals(first.value?.content, "partial");
    test:assertTrue(cutOffStream.next() is LlmConnectionError,
            "Expected an `LlmConnectionError` for a stream that ends before it completes");
    test:assertTrue(cutOffStream.next() is (), "Expected the stream to end after an error");
    test:assertTrue(cutOffSource.isClosed(), "Expected the SSE stream to be closed after an error");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ChatStreamDroppedConnection() returns error? {
    MockSseEventIterator sseSource = new ([
        {data: string `{"id":"chatcmpl-drop","choices":[{"index":0,"delta":{"content":"partial"}}]}`}
    ], dropConnection = true);
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [chunkStream, _] = newChunkStream(sseSource);

    record {|ChatMessageChunk value;|}|Error? first = chunkStream.next();
    if first !is record {|ChatMessageChunk value;|} {
        test:assertFail("Expected the chunk received before the connection dropped");
    }
    test:assertEquals(first.value?.content, "partial");
    test:assertTrue(chunkStream.next() is LlmConnectionError,
            "Expected an `LlmConnectionError` when the connection drops");
    test:assertTrue(chunkStream.next() is (), "Expected the stream to end after an error");
    test:assertTrue(sseSource.isClosed(), "Expected the SSE stream to be closed after an error");
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ChatStreamOutputMessage() returns error? {
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [textStream, textIterator] =
        newChunkStream(new (mockTextStreamEvents()));
    _ = check collectChunks(textStream);
    test:assertEquals(textIterator.outputMessage(), {role: ASSISTANT, content: MOCK_CHAT_TEXT_RESPONSE, toolCalls: ()});

    // Tool-call fragments are joined into a single function call with parsed arguments.
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [toolStream, toolIterator] =
        newChunkStream(new (mockToolCallStreamEvents()));
    _ = check collectChunks(toolStream);
    ChatAssistantMessage expected = {
        role: ASSISTANT,
        content: (),
        toolCalls: [{name: "searchFunction", arguments: {"query": "test"}, id: "call_search"}]
    };
    test:assertEquals(toolIterator.outputMessage(), expected);

    // Nothing is recorded when no content or tool call was received.
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [emptyStream, emptyIterator] =
        newChunkStream(new ([{data: "[DONE]"}]));
    _ = check collectChunks(emptyStream);
    test:assertEquals(emptyIterator.outputMessage(), ());
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderGenerateAsStreamWithImage() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");

    ImageDocument urlImage = {content: MOCK_IMAGE_URL};
    stream<string, Error?> urlStream = check provider->generateAsStream(`${TRIGGER_IMAGE_PROMPT} ${urlImage}`);
    string[] urlFragments = check from string fragment in urlStream
        select fragment;
    test:assertEquals(urlFragments, ["Hello! ", "How can I help you today?"]);

    ImageDocument binaryImage = {content: [137, 80, 78, 71], metadata: {mimeType: "image/png"}};
    stream<string, Error?> binaryStream = check provider->generateAsStream(`${TRIGGER_IMAGE_PROMPT} ${binaryImage}`);
    string[] binaryFragments = check from string fragment in binaryStream
        select fragment;
    test:assertEquals(binaryFragments, ["Hello! ", "How can I help you today?"]);
}

@test:Config {
    groups: ["wso2-model-provider"]
}
function testWso2ModelProviderGenerateAsStreamWithDocuments() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");

    TextDocument textDocument = {content: "Streaming sends partial responses."};
    stream<string, Error?> textStream = check provider->generateAsStream(`Summarize ${textDocument}`);
    string[] fragments = check from string fragment in textStream
        select fragment;
    test:assertEquals(fragments, ["Hello! ", "How can I help you today?"]);

    // Only text and image documents are supported; others fail before the request is sent.
    AudioDocument audioDocument = {content: "https://example.com/talk.mp3"};
    stream<string, Error?>|Error result = provider->generateAsStream(`Transcribe ${audioDocument}`);
    test:assertTrue(result is Error, "Expected an error for an unsupported document type");
}

// ---- tool_calls streaming: parallel calls, request shape, round trip ------------------------------

type AssembledToolCall record {|
    int index;
    string? id;
    string name;
    string arguments;
|};

// Rebuilds the assistant message from a chunk stream the way a caller would: content fragments are
// concatenated and tool-call fragments are grouped by `index`.
function assembleAssistantMessage(ChatMessageChunk[] chunks) returns ChatAssistantMessage|error {
    string content = "";
    map<AssembledToolCall> calls = {};
    foreach ChatMessageChunk chunk in chunks {
        content += chunk?.content ?: "";
        foreach ToolCallChunk fragment in chunk?.toolCalls ?: [] {
            string key = fragment.index.toString();
            AssembledToolCall call = calls[key] ?: {index: fragment.index, id: (), name: "", arguments: ""};
            call.id = fragment?.id ?: call.id;
            call.name = fragment?.name ?: call.name;
            call.arguments += fragment?.arguments ?: "";
            calls[key] = call;
        }
    }
    FunctionCall[] toolCalls = [];
    foreach AssembledToolCall call in from AssembledToolCall c in calls.toArray() order by c.index ascending select c {
        FunctionCall functionCall = {name: call.name, arguments: check call.arguments.fromJsonStringWithType()};
        string? id = call.id;
        if id is string {
            functionCall.id = id;
        }
        toolCalls.push(functionCall);
    }
    return {role: ASSISTANT, content: content == "" ? () : content, toolCalls: toolCalls.length() > 0 ? toolCalls : ()};
}

function weatherAndSearchTools() returns ChatCompletionFunctions[] => [
    ...searchTools(),
    {
        name: "getWeather",
        description: "Get the weather for a city",
        parameters: {'type: "object", properties: {city: {'type: "string"}}}
    }
];

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ModelProviderChatAsStreamWithParallelToolCalls() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    stream<ChatMessageChunk, Error?> chunkStream = check provider->chatAsStream(
        {role: USER, content: "Search for test and get the weather in London"}, weatherAndSearchTools());
    ChatMessageChunk[] chunks = check collectChunks(chunkStream);

    // The prompt-filter event and the role-only delta are skipped: six fragments and a finish chunk remain.
    test:assertEquals(chunks.length(), 7);
    ToolCallChunk[] fragments = [];
    foreach ChatMessageChunk chunk in chunks {
        test:assertEquals(chunk.id, MOCK_STREAM_TOOL_ID);
        test:assertEquals(chunk?.content, ());
        ToolCallChunk[] chunkToolCalls = chunk?.toolCalls ?: [];
        fragments.push(...chunkToolCalls);
    }
    test:assertEquals(fragments, [
        {index: 0, id: "call_search", name: "searchFunction", arguments: ""},
        {index: 1, id: "call_weather", name: "getWeather", arguments: ""},
        {index: 0, arguments: "{\"query\":"},
        {index: 1, arguments: "{\"city\":"},
        {index: 1, arguments: "\"London\"}"},
        {index: 0, arguments: "\"test\"}"}
    ]);
    test:assertEquals(chunks[6]?.finishReason, TOOL_CALLS);

    // The fragments assemble into the same function calls that `chat` returns for this request.
    ChatAssistantMessage assembled = check assembleAssistantMessage(chunks);
    ChatAssistantMessage fromChat = check provider->chat(
        {role: USER, content: "Search for test and get the weather in London"}, weatherAndSearchTools());
    test:assertEquals(assembled.toolCalls, fromChat.toolCalls);
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ChatStreamOutputMessageWithParallelToolCalls() returns error? {
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [toolStream, iterator] =
        newChunkStream(new (mockParallelToolCallStreamEvents()));
    _ = check collectChunks(toolStream);
    // The span output lists every call, ordered by index, with its id.
    test:assertEquals(iterator.outputMessage(), {
        role: ASSISTANT,
        content: (),
        toolCalls: [
            {name: "searchFunction", arguments: {"query": "test"}, id: "call_search"},
            {name: "getWeather", arguments: {"city": "London"}, id: "call_weather"}
        ]
    });
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ModelProviderChatAsStreamSendsToolsApiRequest() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token", temperature = 0.3d);
    ChatCompletionFunctions[] tools = [...searchTools(), {name: "getTime", description: "Get the current time"}];
    stream<ChatMessageChunk, Error?> chunkStream =
        check provider->chatAsStream({role: USER, content: TRIGGER_ECHO_STREAM_REQUEST}, tools, stop = "END");
    ChatAssistantMessage echoed = check assembleAssistantMessage(check collectChunks(chunkStream));
    map<json> sent = check (check (echoed.content ?: "").fromJsonString()).ensureType();

    test:assertEquals(sent["stream"], true);
    test:assertEquals(sent["functions"], (), "The legacy `functions` field must not be sent");
    test:assertEquals(sent["stop"], "END");
    test:assertEquals(sent["temperature"], 0.3d);
    test:assertEquals(sent["product"], "bi");
    test:assertEquals(sent["usageContext"], "model_provider_chat");
    test:assertEquals(sent["tools"], [
        {
            'type: "function",
            'function: {
                name: "searchFunction",
                description: "Search for information",
                parameters: {'type: "object", properties: {query: {'type: "string"}}}
            }
        },
        {
            'type: "function",
            'function: {name: "getTime", description: "Get the current time", parameters: {'type: "object", properties: {}}}
        }
    ]);
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ModelProviderChatAsStreamWithoutToolsSendsNoTools() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    stream<ChatMessageChunk, Error?> chunkStream =
        check provider->chatAsStream({role: USER, content: TRIGGER_ECHO_STREAM_REQUEST});
    ChatAssistantMessage echoed = check assembleAssistantMessage(check collectChunks(chunkStream));
    map<json> sent = check (check (echoed.content ?: "").fromJsonString()).ensureType();
    // The key must be absent, not sent as null.
    test:assertEquals(sent["hasTools"], false);
    test:assertEquals(sent["tools"], ());
    test:assertEquals(sent["functions"], ());
    test:assertEquals(sent["stop"], ());
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ModelProviderChatAsStreamSendsToolCallHistory() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatMessage[] messages = [
        {role: USER, content: "Search for test and get the weather in London"},
        {
            role: ASSISTANT,
            toolCalls: [
                {name: "searchFunction", arguments: {query: "test"}, id: "call_search"},
                {name: "getWeather", arguments: {city: "London"}, id: "call_weather"}
            ]
        },
        {role: FUNCTION, name: "searchFunction", content: "search result", id: "call_search"},
        {role: FUNCTION, name: "getWeather", content: "sunny", id: "call_weather"},
        {role: USER, content: TRIGGER_ECHO_STREAM_REQUEST}
    ];
    stream<ChatMessageChunk, Error?> chunkStream = check provider->chatAsStream(messages);
    ChatAssistantMessage echoed = check assembleAssistantMessage(check collectChunks(chunkStream));
    map<json> sent = check (check (echoed.content ?: "").fromJsonString()).ensureType();
    json[] sentMessages = check sent["messages"].ensureType();
    test:assertEquals(sentMessages[1], {
        role: "assistant",
        tool_calls: [
            {id: "call_search", 'type: "function", 'function: {name: "searchFunction", arguments: "{\"query\":\"test\"}"}},
            {id: "call_weather", 'type: "function", 'function: {name: "getWeather", arguments: "{\"city\":\"London\"}"}}
        ]
    });
    test:assertEquals(sentMessages[2], {role: "tool", tool_call_id: "call_search", content: "search result"});
    test:assertEquals(sentMessages[3], {role: "tool", tool_call_id: "call_weather", content: "sunny"});
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ModelProviderStreamedToolCallsRoundTrip() returns error? {
    // A caller streams the tool calls, runs the tools, and sends the results back with the streamed
    // ids: every tool result must answer a tool call id the model sent.
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    ChatUserMessage question = {role: USER, content: "Search for test and get the weather in London"};
    stream<ChatMessageChunk, Error?> chunkStream = check provider->chatAsStream(question, weatherAndSearchTools());
    ChatAssistantMessage assistant = check assembleAssistantMessage(check collectChunks(chunkStream));
    FunctionCall[] calls = assistant.toolCalls ?: [];
    test:assertEquals(calls.length(), 2);

    ChatMessage[] history = [question, assistant];
    foreach FunctionCall call in calls {
        string id = check call.id.ensureType();
        history.push({role: FUNCTION, name: call.name, content: call.name + " result", id});
    }
    // The mock echoes the request messages when the last message is a tool result.
    ChatAssistantMessage answer = check provider->chat(history, weatherAndSearchTools());
    json[] sentMessages = check (check (answer.content ?: "").fromJsonString()).ensureType();
    test:assertEquals(sentMessages[2], {role: "tool", tool_call_id: "call_search", content: "searchFunction result"});
    test:assertEquals(sentMessages[3], {role: "tool", tool_call_id: "call_weather", content: "getWeather result"});
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ModelProviderChatAsStreamErrorIncludesProviderMessage() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "context-overflow-token");
    stream<ChatMessageChunk, Error?>|Error result = provider->chatAsStream({role: USER, content: "Hello"});
    if result !is LlmConnectionError {
        test:assertFail("Expected an LlmConnectionError");
    }
    test:assertEquals(result.message(), "Error while connecting to the model: " + MOCK_CONTEXT_LENGTH_ERROR);

    Wso2ModelProvider expired = check new (MOCK_CHAT_URL, "expired-token");
    stream<string, Error?>|Error generated = expired->generateAsStream(`Hello`);
    if generated !is LlmConnectionError {
        test:assertFail("Expected an LlmConnectionError");
    }
    test:assertEquals(generated.message(),
        "Error while connecting to the model: {\"code\":\"900901\", \"description\":\"Invalid Credentials\"}");
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2StreamChunkWithPartialUsage() returns error? {
    // A usage object without some of the counts must not fail the chunk that carries it.
    Wso2StreamChunk chunk = check jsondata:parseString(
        string `{"id":"c1","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":3}}`);
    test:assertEquals(chunk?.usage?.promptTokens, 3);
    test:assertEquals(chunk?.usage?.completionTokens, ());

    Wso2StreamChunk nullCounts = check jsondata:parseString(
        string `{"id":"c1","choices":[],"usage":{"prompt_tokens":null,"completion_tokens":5,"total_tokens":null}}`);
    test:assertEquals(nullCounts?.usage?.completionTokens, 5);
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2StreamToolCallChunkMapping() returns error? {
    // Each delta entry keeps its own index; only the fields that were sent are set.
    ChatMessageChunk? mapped = check mapWso2StreamChunk({
        id: "c1",
        choices: [
            {
                index: 0,
                delta: {
                    toolCalls: [
                        {index: 0, id: "call_a", 'type: "function", 'function: {name: "a", arguments: ""}},
                        {index: 1, id: "call_b", 'type: "function", 'function: {name: "b", arguments: "{}"}}
                    ]
                }
            }
        ]
    });
    ChatMessageChunk expected = {
        id: "c1",
        role: ASSISTANT,
        toolCalls: [{index: 0, id: "call_a", name: "a", arguments: ""}, {index: 1, id: "call_b", name: "b", arguments: "{}"}]
    };
    test:assertEquals(mapped, expected);

    // Null and empty ids and names are left out.
    ChatMessageChunk expectedSparse = {role: ASSISTANT, toolCalls: [{index: 0, arguments: "{"}, {index: 1, arguments: "}"}]};
    test:assertEquals(mapWso2StreamChunk({
        choices: [{delta: {toolCalls: [{index: 0, id: (), 'function: {name: "", arguments: "{"}}, {index: 1, 'function: {arguments: "}"}}]}}]
    }), expectedSparse);

    // A fragment without an index is rejected, because it could belong to any of the parallel calls.
    ChatMessageChunk?|Error noIndex = mapWso2StreamChunk({choices: [{delta: {toolCalls: [{'function: {arguments: "{"}}]}}]});
    test:assertTrue(noIndex is LlmInvalidResponseError, "Expected an LlmInvalidResponseError for a tool call without an index");

    // An empty tool_calls array carries nothing for the caller.
    test:assertEquals(mapWso2StreamChunk({choices: [{delta: {toolCalls: []}}]}), ());

    // Content and tool calls in the same delta are both kept.
    ChatMessageChunk expectedMixed = {role: ASSISTANT, content: "Let me check.", toolCalls: [{index: 0, id: "call_a"}]};
    test:assertEquals(mapWso2StreamChunk({choices: [{delta: {content: "Let me check.", toolCalls: [{index: 0, id: "call_a"}]}}]}),
        expectedMixed);
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testStreamedToolCallsToFunctionCalls() {
    test:assertEquals(toFunctionCalls([
        {index: 2, id: "call_c", name: "c", argumentFragments: ["{\"x\"", ":1}"]},
        {index: 0, id: "call_a", name: "a"},
        {index: 1, name: "b", argumentFragments: ["{\"cut off"]}
    ]), [
        // An empty argument string means no arguments.
        {name: "a", arguments: {}, id: "call_a"},
        // Arguments that are not a complete JSON object are left out; a call without an id has none.
        {name: "b", arguments: ()},
        {name: "c", arguments: {"x": 1}, id: "call_c"}
    ]);
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ModelProviderConcurrentStreams() returns error? {
    Wso2ModelProvider provider = check new (MOCK_CHAT_URL, "test-token");
    future<string|error>[] futures = [];
    foreach int i in 0 ..< 8 {
        future<string|error> f = start streamText(provider, i % 2 == 0);
        futures.push(f);
    }
    foreach future<string|error> f in futures {
        string|error text = wait f;
        if text is error {
            test:assertFail("Concurrent stream failed: " + text.message());
        }
        test:assertEquals(text, MOCK_CHAT_TEXT_RESPONSE);
    }
}

isolated function streamText(Wso2ModelProvider provider, boolean useGenerate) returns string|error {
    string text = "";
    if useGenerate {
        stream<string, Error?> fragments = check provider->generateAsStream(`Hello`);
        check from string fragment in fragments
            do {
                text += fragment;
            };
        return text;
    }
    stream<ChatMessageChunk, Error?> chunks = check provider->chatAsStream({role: USER, content: "Hello"});
    check from ChatMessageChunk chunk in chunks
        do {
            text += chunk?.content ?: "";
        };
    return text;
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ModelProviderAgentStillUsesChatWithStreamingSupport() returns error? {
    // Agents keep using the blocking `chat`: adding the streaming methods must not change an agent run.
    Agent agent = check newWso2ModelProviderHitlAgent();
    string|Error result = agent.run("Delete the file /tmp/old-report.txt, transfer 5000 to Alice, and transfer 50 to Bob.",
        "wso2-provider-streaming-regression-session");
    test:assertTrue(result is ApprovalRequiredError, "Expected the same approval pause as without streaming");
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2StreamChunkWithExplicitNulls() returns error? {
    // Gateways send an explicit `null` for fields that don't apply to an event; it must not fail the chunk.
    Wso2StreamChunk usageOnly = check jsondata:parseString(
        string `{"id":"c1","model":null,"choices":null,"usage":{"prompt_tokens":3,"completion_tokens":5},"error":null}`);
    test:assertEquals(usageOnly?.usage?.completionTokens, 5);
    test:assertEquals(mapWso2StreamChunk(usageOnly), ());

    Wso2StreamChunk filtered = check jsondata:parseString(
        string `{"id":null,"choices":[{"index":null,"delta":null,"finish_reason":"content_filter"}]}`);
    test:assertEquals(mapWso2StreamChunk(filtered), <ChatMessageChunk>{role: ASSISTANT, finishReason: CONTENT_FILTER});

    Wso2StreamChunk nullToolCallFields = check jsondata:parseString(string `{"choices":[{"delta":{"content":null,
        "tool_calls":[{"index":0,"id":null,"type":null,"function":{"name":null,"arguments":"{}"}}]}}]}`);
    test:assertEquals(mapWso2StreamChunk(nullToolCallFields), <ChatMessageChunk>{role: ASSISTANT, toolCalls: [{index: 0, arguments: "{}"}]});
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ChatStreamWithExplicitNullEvents() returns error? {
    // A stream whose final usage event has `"choices":null` still completes with all its chunks.
    http:SseEvent[] events = mockTextStreamEvents();
    http:SseEvent done = events.pop();
    events.push({data: string `{"id":"${MOCK_STREAM_TEXT_ID}","choices":null,"usage":{"prompt_tokens":1}}`}, done);
    MockSseEventIterator sseSource = new (events);
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [chunkStream, _] = newChunkStream(sseSource);
    ChatMessageChunk[] chunks = check collectChunks(chunkStream);
    test:assertEquals(chunks.length(), 3);
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ChatStreamReadErrorAfterFinishReason() returns error? {
    // The connection fails after the finish reason but before `[DONE]`: the whole answer was delivered,
    // so the stream ends normally.
    http:SseEvent[] events = mockTextStreamEvents();
    _ = events.pop();
    MockSseEventIterator sseSource = new (events, dropConnection = true);
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [chunkStream, iterator] = newChunkStream(sseSource);
    ChatMessageChunk[] chunks = check collectChunks(chunkStream);
    test:assertEquals(chunks.length(), 3);
    test:assertEquals(chunks[2]?.finishReason, STOP);
    test:assertTrue(sseSource.isClosed(), "Expected the SSE stream to be closed");
    test:assertEquals(iterator.outputMessage(), {role: ASSISTANT, content: MOCK_CHAT_TEXT_RESPONSE, toolCalls: ()});
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2StreamErrorMessage() {
    test:assertEquals(wso2StreamErrorMessage({message: "quota exceeded", code: 429}), "quota exceeded");
    test:assertEquals(wso2StreamErrorMessage("rate limited"), "rate limited");
    test:assertEquals(wso2StreamErrorMessage({code: 500}),
            "The model returned an error while streaming the response: {\"code\":500}");
    test:assertEquals(wso2StreamErrorMessage(""),
            "The model returned an error while streaming the response: \"\"");
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ChatStreamPlainStringProviderError() returns error? {
    MockSseEventIterator sseSource = new ([
        {data: string `{"id":"chatcmpl-err","choices":[{"index":0,"delta":{"content":"partial"}}]}`},
        {data: string `{"error":"rate limited"}`}
    ]);
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [chunkStream, _] = newChunkStream(sseSource);
    record {|ChatMessageChunk value;|}|Error? first = chunkStream.next();
    test:assertTrue(first is record {|ChatMessageChunk value;|}, "Expected the chunk before the error");
    record {|ChatMessageChunk value;|}|Error? second = chunkStream.next();
    if second !is LlmInvalidResponseError {
        test:assertFail("Expected an `LlmInvalidResponseError` for a plain-string provider error");
    }
    test:assertEquals(second.message(), "rate limited");
    test:assertTrue(sseSource.isClosed(), "Expected the SSE stream to be closed after an error");
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testWso2ChatStreamDoesNotKeepOutputWhenNotRecording() returns error? {
    // With tracing disabled the output isn't kept, but every chunk still reaches the caller.
    MockSseEventIterator sseSource = new (mockParallelToolCallStreamEvents());
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [chunkStream, iterator] =
        newChunkStream(sseSource, recordOutput = false);
    ChatMessageChunk[] chunks = check collectChunks(chunkStream);
    test:assertTrue(chunks.length() > 0);
    test:assertEquals(iterator.outputMessage(), ());
}

// Runs `toTextStream` over `chunks` and returns the text it yields and how it ended.
function readTextStream(ChatMessageChunk[] chunks) returns [string[], Error?] {
    stream<ChatMessageChunk, Error?> chunkStream = chunks.toStream();
    stream<string, Error?> textStream = toTextStream(chunkStream);
    string[] fragments = [];
    while true {
        record {|string value;|}|Error? next = textStream.next();
        if next !is record {|string value;|} {
            return [fragments, next];
        }
        fragments.push(next.value);
    }
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testTextStreamEndsWithErrorWhenAnswerIsIncomplete() {
    // A complete answer ends normally.
    [string[], Error?] [stopped, stopEnd] = readTextStream([
        {role: ASSISTANT, content: "Hello"},
        {role: ASSISTANT, content: " world", finishReason: STOP}
    ]);
    test:assertEquals(stopped, ["Hello", " world"]);
    test:assertEquals(stopEnd, ());

    // The token limit: the text received is delivered, then the stream fails. The usage-only
    // chunk after the finish reason is still read and yields nothing.
    [string[], Error?] [cut, cutEnd] = readTextStream([
        {role: ASSISTANT, content: "Hello"},
        {role: ASSISTANT, content: " wor", finishReason: LENGTH},
        {role: ASSISTANT, content: "ignored"}
    ]);
    test:assertEquals(cut, ["Hello", " wor"]);
    if cutEnd !is LlmInvalidGenerationError {
        test:assertFail("Expected an `LlmInvalidGenerationError` when the answer hits the token limit");
    }
    test:assertTrue(cutEnd.message().includes("maximum number of tokens"));

    // The content filter, on a finish-only chunk.
    [string[], Error?] [filtered, filteredEnd] = readTextStream([
        {role: ASSISTANT, content: "Hello"},
        {role: ASSISTANT, finishReason: CONTENT_FILTER}
    ]);
    test:assertEquals(filtered, ["Hello"]);
    if filteredEnd !is LlmInvalidGenerationError {
        test:assertFail("Expected an `LlmInvalidGenerationError` when the content filter stops the answer");
    }
    test:assertTrue(filteredEnd.message().includes("content filter"));

    // Tool calls and unknown reasons don't make the text incomplete.
    [string[], Error?] [other, otherEnd] = readTextStream([{role: ASSISTANT, content: "Hi", finishReason: OTHER}]);
    test:assertEquals(other, ["Hi"]);
    test:assertEquals(otherEnd, ());
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testChatMessageChunkLeavesOutAbsentFields() returns error? {
    // Fields a chunk doesn't carry are absent, so they don't appear in its JSON.
    ChatMessageChunk? chunk = check mapWso2StreamChunk({id: "c1", choices: [{index: 0, delta: {content: "Hi"}}]});
    test:assertEquals(chunk.toJson(), {id: "c1", role: "assistant", content: "Hi"});
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testToTextStreamCloseClosesChunkStream() returns error? {
    MockSseEventIterator sseSource = new (mockTextStreamEvents());
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [chunkStream, _] = newChunkStream(sseSource);
    stream<string, Error?> textStream = toTextStream(chunkStream);

    record {|string value;|}|Error? first = textStream.next();
    if first !is record {|string value;|} {
        test:assertFail("Expected a text fragment before closing the stream");
    }
    test:assertEquals(first.value, "Hello! ");
    check textStream.close();
    test:assertTrue(sseSource.isClosed(), "Expected closing the text stream to close the SSE stream");
}

@test:Config {
    groups: ["wso2-model-provider", "wso2-stream"]
}
function testTextStreamKeepsProviderErrorAfterIncompleteFinish() returns error? {
    // The model stops at its token limit, then sends an error: the model's error is reported,
    // not the generic incomplete-answer error.
    MockSseEventIterator sseSource = new ([
        {data: string `{"id":"c1","choices":[{"index":0,"delta":{"content":"Hello"},"finish_reason":"length"}]}`},
        {data: string `{"error":{"message":"gateway failed"}}`}
    ]);
    [stream<ChatMessageChunk, Error?>, Wso2ChatStreamIterator] [chunkStream, _] = newChunkStream(sseSource);
    stream<string, Error?> textStream = toTextStream(chunkStream);
    record {|string value;|}|Error? first = textStream.next();
    if first !is record {|string value;|} {
        test:assertFail("Expected the text before the error");
    }
    test:assertEquals(first.value, "Hello");
    record {|string value;|}|Error? second = textStream.next();
    if second !is LlmInvalidGenerationError {
        test:assertFail("Expected an LlmInvalidGenerationError for the incomplete answer");
    }
    test:assertEquals(second.message(), "gateway failed");
    test:assertTrue(second.cause() is LlmInvalidResponseError, "Expected the model's error as the cause");
}
