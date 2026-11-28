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


// A bare JSON-RPC agent, written out by hand so that these tests need only `http`: the toolkit has to reach an agent
// that offers no HTTP+JSON interface at all. It answers `SendStreamingMessage` with a stream of JSON-RPC responses.

import ballerina/a2a;
import ballerina/http;
import ballerina/test;

const int A2A_JSONRPC_TEST_PORT = 19305;
final string a2aJsonRpcUrl = string `http://localhost:${A2A_JSONRPC_TEST_PORT}`;

listener http:Listener a2aJsonRpcListener = new (A2A_JSONRPC_TEST_PORT);

isolated function a2aJsonRpcCard() returns a2a:AgentCard {
    a2a:AgentCard card = a2aCard("Json Rpc Agent", interfaces = [
        {url: a2aJsonRpcUrl + "/rpc", protocolBinding: "JSONRPC", protocolVersion: "1.0"}
    ]);
    card.capabilities.streaming = true;
    return card;
}

isolated function a2aJsonRpcEvent(json id, json event) returns http:SseEvent =>
    {data: {jsonrpc: "2.0", id, result: event}.toJsonString()};

service / on a2aJsonRpcListener {
    resource function get \.well\-known/agent\-card\.json() returns json => a2aJsonRpcCard().toJson();

    resource function post rpc(http:Request req) returns stream<http:SseEvent, error?>|error {
        json body = check req.getJsonPayload();
        json id = check body.id;
        string method = (check body.method).toString();
        if method != "SendStreamingMessage" {
            return error(string `this agent only streams, not ${method}`);
        }
        json[] parts = <json[]>check body.params.message.parts;
        string text = (check parts[0].text).toString();
        if text.startsWith("echo ") {
            string echoed = text.substring(5);
            return [
                a2aJsonRpcEvent(id, {task: {id: "rpc-task", contextId: "rpc-context",
                    status: {state: "TASK_STATE_WORKING"}}}),
                a2aJsonRpcEvent(id, {artifactUpdate: {taskId: "rpc-task", contextId: "rpc-context",
                    artifact: {artifactId: "result", parts: [{text: echoed}]}}}),
                a2aJsonRpcEvent(id, {statusUpdate: {taskId: "rpc-task", contextId: "rpc-context",
                    status: {state: "TASK_STATE_COMPLETED"}}})
            ].toStream();
        }
        return [
            a2aJsonRpcEvent(id, {message: {messageId: "rpc-direct", role: "ROLE_AGENT",
                parts: [{text: string `direct: ${text}`}]}})
        ].toStream();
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
