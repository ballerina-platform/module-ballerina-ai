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


// A bare agent written out by hand, so that these tests need only `http`. It serves the JSON-RPC binding, and for the
// tests of which binding is chosen, a minimal HTTP+JSON binding beside it. Each binding counts the calls it receives,
// so a test can tell which one the toolkit used: the replies alone are the same whichever binding carried them.
//
// Every agent is served under its own path, `/{agent}/rpc` and `/{agent}/rest`; the card of `/rpc` alone is served at
// the root, for the test that starts from the agent's address.
//
// JSON-RPC triggers, matched on the message text:
//   "echo X"   -> a task whose artifact is X
//   "ask"      -> INPUT_REQUIRED, asking "which one?"; a follow-up on that task completes with the follow-up text
//   otherwise  -> a direct message, "direct: <text>"
// The HTTP+JSON binding answers every message directly, "rest: <text>".

import ballerina/a2a;
import ballerina/http;
import ballerina/test;

const int A2A_JSONRPC_TEST_PORT = 19305;
final string a2aJsonRpcUrl = string `http://localhost:${A2A_JSONRPC_TEST_PORT}`;

listener http:Listener a2aJsonRpcListener = new (A2A_JSONRPC_TEST_PORT);

isolated map<string[]> a2aBindingCalls = {};

isolated function a2aNoteBindingCall(string agent, string call) {
    lock {
        string[] calls = a2aBindingCalls[agent] ?: [];
        calls.push(call);
        a2aBindingCalls[agent] = calls;
    }
}

// What the agent served under `agent` received, as `JSONRPC <method>` or `HTTP+JSON <path>`, in order.
isolated function a2aBindingCallsOf(string agent) returns string[] {
    lock {
        return (a2aBindingCalls[agent] ?: []).clone();
    }
}

isolated function a2aJsonRpcInterface(string agent, string version = "1.0") returns a2a:AgentInterface =>
    {url: string `${a2aJsonRpcUrl}/${agent}/rpc`, protocolBinding: "JSONRPC", protocolVersion: version};

isolated function a2aRestInterface(string agent) returns a2a:AgentInterface =>
    {url: string `${a2aJsonRpcUrl}/${agent}/rest`, protocolBinding: "HTTP+JSON", protocolVersion: "1.0"};

isolated function a2aHandWrittenCard(string name, a2a:AgentInterface[] interfaces, boolean streaming = true)
        returns a2a:AgentCard {
    a2a:AgentCard card = a2aCard(name, interfaces = interfaces);
    card.capabilities.streaming = streaming;
    return card;
}

isolated function a2aJsonRpcCard() returns a2a:AgentCard =>
    a2aHandWrittenCard("Json Rpc Agent", [{url: a2aJsonRpcUrl + "/rpc", protocolBinding: "JSONRPC", protocolVersion: "1.0"}]);

isolated function a2aRpcResult(json id, json result) returns json => {jsonrpc: "2.0", id, result};

isolated function a2aAgentText(string text) returns json =>
    {messageId: "reply", role: "ROLE_AGENT", parts: [{text}]};

// The events of one JSON-RPC reply. A streaming call gets each as an event; a blocking call gets the last.
isolated function a2aJsonRpcEvents(json message) returns json[]|error {
    json[] parts = <json[]>check message.parts;
    string text = (check parts[0].text).toString();
    json|error taskId = message.taskId;
    if taskId is string {
        json context = check message.contextId;
        return [{task: {id: taskId, contextId: context, status: {state: "TASK_STATE_COMPLETED"},
            artifacts: [{artifactId: "result", parts: [{text}]}]}}];
    }
    if text == "ask" {
        return [{task: {id: "rpc-question", contextId: "rpc-context", status: {state: "TASK_STATE_INPUT_REQUIRED",
            message: a2aAgentText("which one?")}}}];
    }
    if text.startsWith("echo ") {
        json done = {task: {id: "rpc-task", contextId: "rpc-context", status: {state: "TASK_STATE_COMPLETED"},
            artifacts: [{artifactId: "result", parts: [{text: text.substring(5)}]}]}};
        return [
            {task: {id: "rpc-task", contextId: "rpc-context", status: {state: "TASK_STATE_WORKING"}}},
            {artifactUpdate: {taskId: "rpc-task", contextId: "rpc-context",
                artifact: {artifactId: "result", parts: [{text: text.substring(5)}]}}},
            done
        ];
    }
    return [{message: a2aAgentText(string `direct: ${text}`)}];
}

isolated function a2aServeJsonRpc(string agent, http:Request req) returns http:Response|stream<http:SseEvent, error?>|error {
    json body = check req.getJsonPayload();
    json id = check body.id;
    string method = (check body.method).toString();
    a2aNoteBindingCall(agent, string `JSONRPC ${method}`);
    json[] events = check a2aJsonRpcEvents(check body.params.message);
    if method == "SendStreamingMessage" {
        return from json event in events select <http:SseEvent>{data: a2aRpcResult(id, event).toJsonString()};
    }
    http:Response response = new;
    // A blocking call answers with what the task came to: the last event.
    json last = events[events.length() - 1];
    json|error task = last.task;
    json|error message = last.message;
    response.setJsonPayload(a2aRpcResult(id, task is json ? {task} : {message: message is json ? message : ()}));
    return response;
}

isolated function a2aRestReply(json body) returns json|error {
    json[] parts = <json[]>check body.message.parts;
    return {message: a2aAgentText(string `rest: ${(check parts[0].text).toString()}`)};
}

service / on a2aJsonRpcListener {
    resource function get \.well\-known/agent\-card\.json() returns json => a2aJsonRpcCard().toJson();

    resource function post rpc(http:Request req) returns http:Response|stream<http:SseEvent, error?>|error =>
        a2aServeJsonRpc("", req);

    resource function post [string agent]/rpc(http:Request req)
            returns http:Response|stream<http:SseEvent, error?>|error => a2aServeJsonRpc(agent, req);

    resource function post [string agent]/rest/message\:stream(@http:Payload json body)
            returns stream<http:SseEvent, error?>|error {
        a2aNoteBindingCall(agent, "HTTP+JSON message:stream");
        return [<http:SseEvent>{data: (check a2aRestReply(body)).toJsonString()}].toStream();
    }

    resource function post [string agent]/rest/message\:send(@http:Payload json body) returns json|error {
        a2aNoteBindingCall(agent, "HTTP+JSON message:send");
        return a2aRestReply(body);
    }
}

@test:Config {groups: ["a2a"]}
function testA2aAskReachesAnAgentThatOffersOnlyJsonRpc() returns error? {
    A2aToolKit toolkit = check new (a2aJsonRpcUrl);
    test:assertEquals(a2aOnlyTool(toolkit).name, "askJsonRpcAgent");
    test:assertEquals(check a2aAsk(toolkit, "echo hello"), "hello", "a task's artifact comes back as the answer");
    test:assertEquals(check a2aAsk(toolkit, "hi"), "direct: hi", "a direct reply comes back as it is");
}

@test:Config {groups: ["a2a"]}
function testA2aToolKitTakesAJsonRpcCardAlreadyInHand() returns error? {
    A2aToolKit toolkit = check new (a2aJsonRpcCard());
    test:assertEquals(check a2aAsk(toolkit, "echo from a card"), "from a card");
}

// Specification 8.3.2: a client MUST take the first interface it supports, in the card's order. With both bindings
// offered, the order in the card decides, in either direction.
@test:Config {groups: ["a2a"]}
function testA2aToolKitTakesTheBindingTheCardListsFirst() returns error? {
    A2aToolKit restFirst = check new (a2aHandWrittenCard("Rest First",
            [a2aRestInterface("rest-first"), a2aJsonRpcInterface("rest-first")]));
    test:assertEquals(check a2aAsk(restFirst, "hi"), "rest: hi");
    test:assertEquals(a2aBindingCallsOf("rest-first"), ["HTTP+JSON message:stream"]);

    A2aToolKit rpcFirst = check new (a2aHandWrittenCard("Rpc First",
            [a2aJsonRpcInterface("rpc-first"), a2aRestInterface("rpc-first")]));
    test:assertEquals(check a2aAsk(rpcFirst, "hi"), "direct: hi");
    test:assertEquals(a2aBindingCallsOf("rpc-first"), ["JSONRPC SendStreamingMessage"]);
}

// An interface for another protocol version is not one the client supports, so the next one in the card is taken.
@test:Config {groups: ["a2a"]}
function testA2aToolKitSkipsAJsonRpcInterfaceOfAnotherVersion() returns error? {
    A2aToolKit toolkit = check new (a2aHandWrittenCard("Old Rpc",
            [a2aJsonRpcInterface("old-rpc", "0.3"), a2aRestInterface("old-rpc")]));
    test:assertEquals(check a2aAsk(toolkit, "hi"), "rest: hi");
    test:assertEquals(a2aBindingCallsOf("old-rpc"), ["HTTP+JSON message:stream"]);
}

// An agent that cannot stream is called with one blocking `SendMessage`.
@test:Config {groups: ["a2a"]}
function testA2aAskOverJsonRpcWithoutStreaming() returns error? {
    A2aToolKit toolkit = check new (a2aHandWrittenCard("Blocking Rpc", [a2aJsonRpcInterface("blocking")],
            streaming = false));
    test:assertEquals(check a2aAsk(toolkit, "echo hello"), "hello");
    test:assertEquals(check a2aAsk(toolkit, "hi"), "direct: hi");
    test:assertEquals(a2aBindingCallsOf("blocking"), ["JSONRPC SendMessage", "JSONRPC SendMessage"]);
}

// A question from the agent comes back to the model, and its answer goes to the open task, over JSON-RPC as over
// HTTP+JSON.
@test:Config {groups: ["a2a"]}
function testA2aAskAnswersAQuestionOverJsonRpc() returns error? {
    A2aToolKit toolkit = check new (a2aHandWrittenCard("Asking Rpc", [a2aJsonRpcInterface("asking")]));
    string question = check a2aAsk(toolkit, "ask");
    test:assertTrue(question.startsWith("[INPUT_REQUIRED] which one?"), question);
    test:assertEquals(check a2aAsk(toolkit, "the red one"), "the red one",
            "the answer is sent to the task that asked, which completes with it");
}
