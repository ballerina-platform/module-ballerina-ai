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

import ballerina/a2a;
import ballerina/http;
import ballerina/lang.runtime;
import ballerina/test;

// A bare HTTP+JSON agent that misbehaves on request, for what a real agent cannot be made to do: refuse to cancel a
// task, reject a conversation id, and finish a task between two reads of it. The card says it cannot stream, so every
// request is one blocking call.

const int A2A_FAULT_TEST_PORT = 19304;
final string a2aFaultUrl = string `http://localhost:${A2A_FAULT_TEST_PORT}`;

listener http:Listener a2aFaultListener = new (A2A_FAULT_TEST_PORT);

// How many times each task was read, to finish "race" tasks on their second read.
isolated map<int> a2aFaultReads = {};
isolated int a2aFaultTasks = 0;

isolated function a2aFaultTaskJson(string id, string state, string? text = ()) returns json {
    map<json> task = {id, contextId: "fault-context", status: {state}};
    if text is string {
        task["artifacts"] = [{artifactId: "result", parts: [{text}]}];
    }
    return task;
}

isolated function a2aFaultError(int statusCode, string status, string reason, string message) returns http:Response {
    http:Response response = new;
    response.statusCode = statusCode;
    response.setJsonPayload({
        "error": {
            "code": statusCode,
            "status": status,
            "message": message,
            "details": [{"@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": reason, "domain": "a2a-protocol.org"}]
        }
    });
    return response;
}

service / on a2aFaultListener {
    resource function post message\:send(@http:Payload json body) returns http:Response|json|error {
        json message = check body.message;
        json|error contextId = message.contextId;
        if contextId is string && contextId == "gone-context" {
            return a2aFaultError(404, "NOT_FOUND", "TASK_NOT_FOUND", "no such conversation");
        }
        json[] parts = <json[]>check message.parts;
        string text = (check parts[0].text).toString();
        if text == "running" || text == "race" {
            int n = 0;
            lock {
                a2aFaultTasks += 1;
                n = a2aFaultTasks;
            }
            return {task: a2aFaultTaskJson(string `${text}-${n}`, "TASK_STATE_WORKING")};
        }
        return {message: {messageId: "fault-direct", role: "ROLE_AGENT", parts: [{text: "direct reply"}]}};
    }

    resource function get tasks/[string id]() returns json {
        int reads = 0;
        lock {
            reads = (a2aFaultReads[id] ?: 0) + 1;
            a2aFaultReads[id] = reads;
        }
        if id.startsWith("race-") && reads >= 2 {
            return a2aFaultTaskJson(id, "TASK_STATE_COMPLETED", "race done");
        }
        return a2aFaultTaskJson(id, "TASK_STATE_WORKING");
    }

    // `tasks/{id}:cancel`: this agent never cancels.
    resource function post tasks/[string idAndAction]() returns http:Response {
        return a2aFaultError(409, "FAILED_PRECONDITION", "TASK_NOT_CANCELABLE", "this agent cannot cancel");
    }
}

isolated function a2aFaultCard() returns a2a:AgentCard {
    a2a:AgentCard card = a2aCard("Faulty Agent", interfaces = [
        {url: a2aFaultUrl, protocolBinding: "HTTP+JSON", protocolVersion: "1.0"}
    ]);
    card.capabilities.streaming = false;
    return card;
}

// A new request is sent while an earlier task is still running, and an empty request checks on the earlier one.
@test:Config {groups: ["a2a"]}
function testA2aSendsANewRequestWhileAnEarlierTaskIsStillRunning() returns error? {
    A2aToolKit toolkit = check new (a2aFaultCard(), taskWaitTimeout = 0.2);
    test:assertTrue((check a2aAsk(toolkit, "running", "busy")).startsWith("[WORKING]"));
    test:assertEquals(check a2aAsk(toolkit, "hello", "busy"), "direct reply", "the new request was delivered");
    string checked = check a2aAsk(toolkit, "", "busy");
    test:assertTrue(checked.startsWith("[WORKING] The agent is still working on 1 earlier request(s): \"running\""),
            checked);
    test:assertEquals((toolkit.conversationOf("busy")?.pending ?: []).length(), 1, "the running task is kept");
}

// By default a task that shows no progress is never cancelled: a long job that reports nothing is left to finish.
@test:Config {groups: ["a2a"]}
function testA2aDoesNotCancelAQuietTaskByDefault() returns error? {
    A2aToolKit toolkit = check new (a2aFaultCard(), taskWaitTimeout = 0.2);
    test:assertTrue((check a2aAsk(toolkit, "running", "quiet")).startsWith("[WORKING]"));
    runtime:sleep(0.5);
    foreach int _ in 0 ..< 4 {
        test:assertEquals(check a2aAsk(toolkit, "hello", "quiet"), "direct reply");
    }
    test:assertEquals((toolkit.conversationOf("quiet")?.pending ?: []).length(), 1, "the quiet task is still kept");
}

// With `cancelStalledTaskAfter`, a task that has shown no progress for that long is cancelled when a later call reads
// it, however often the model called in between.
@test:Config {groups: ["a2a"]}
function testA2aCancelsATaskThatShowedNoProgressForTheConfiguredTime() returns error? {
    A2aToolKit toolkit = check new (a2aFaultCard(), taskWaitTimeout = 0.2, cancelStalledTaskAfter = 1);
    test:assertTrue((check a2aAsk(toolkit, "running", "no-cancel")).startsWith("[WORKING]"));
    foreach int _ in 0 ..< 3 {
        test:assertEquals(check a2aAsk(toolkit, "hello", "no-cancel"), "direct reply",
                "calling often does not cancel a task before its time");
    }
    runtime:sleep(1.1);
    string moved = check a2aAsk(toolkit, "next", "no-cancel");
    test:assertTrue(moved.includes("(\"running\") showed no progress for 1 seconds"), moved);
    test:assertTrue(moved.includes("the toolkit stopped waiting for it"), moved);
    test:assertTrue(moved.includes("did not confirm that it was cancelled"), moved);
    test:assertFalse(moved.includes("so it was cancelled"), moved);
    test:assertTrue(moved.endsWith("Reply to the request you just sent: direct reply"), moved);
    test:assertEquals(toolkit.conversationOf("no-cancel")?.pending, (), "the cancelled task is forgotten");
}

@test:Config {groups: ["a2a"]}
function testA2aAskDoesNotBringBackAConversationTheAgentRejected() returns error? {
    A2aToolKit toolkit = check new (a2aFaultCard());
    toolkit.store("rejected", {remoteSessionId: "gone-context"});
    // The agent rejects the conversation, the request is sent again as a new one, and the agent answers directly
    // with no context of its own.
    test:assertEquals(check a2aAsk(toolkit, "hello", "rejected"), "direct reply");
    test:assertEquals(toolkit.conversationOf("rejected")?.remoteSessionId, (),
            "the rejected conversation is not stored again");
    test:assertEquals(check a2aAsk(toolkit, "hello again", "rejected"), "direct reply");
}

// An answer to a question is not resent on its own when the agent has forgotten the task: it would reach the agent
// as a bare answer with no question. The model is told to restate the whole request.
@test:Config {groups: ["a2a"]}
function testA2aAskDoesNotResendAnAnswerTheAgentNoLongerHasAQuestionFor() returns error? {
    A2aToolKit toolkit = check new (a2aFaultCard());
    toolkit.store("lost-question", {remoteSessionId: "gone-context",
        question: {taskId: "asked-1", status: {state: a2a:TASK_STATE_INPUT_REQUIRED}}});
    string|error reply = a2aAsk(toolkit, "the small one", "lost-question");
    if reply is string {
        test:assertFail("an answer whose task is gone must not be sent as a new request: " + reply);
    }
    test:assertTrue(reply.message().includes("answer was not delivered"), reply.message());
    test:assertTrue(reply.message().includes("full request"), reply.message());
    test:assertEquals(toolkit.conversationOf("lost-question"), {}, "the lost conversation is forgotten");
    test:assertEquals(check a2aAsk(toolkit, "small coffee, please", "lost-question"), "direct reply");
}

// An agent that cannot stream: the request returns at once, and the toolkit reads the task until it finishes.
@test:Config {groups: ["a2a"]}
function testA2aReadsAnAgentThatCannotStreamUntilItsTaskFinishes() returns error? {
    A2aToolKit toolkit = check new (a2aFaultCard());
    test:assertEquals(check a2aAsk(toolkit, "race", "waits"), "race done");
}

// A task still running after `taskWaitTimeout` is reported as running, and its result comes with a later call.
@test:Config {groups: ["a2a"]}
function testA2aReturnsAnEarlierResultWithTheNextReply() returns error? {
    A2aToolKit toolkit = check new (a2aFaultCard(), taskWaitTimeout = 0.2);
    test:assertTrue((check a2aAsk(toolkit, "race", "finishes")).startsWith("[WORKING]"));
    string reply = check a2aAsk(toolkit, "next", "finishes");
    test:assertEquals(reply, "Result of an earlier request (\"race\"): race done\n\nReply to the request you just "
        + "sent: direct reply");
}

@test:Config {groups: ["a2a"]}
function testA2aCredentialsOverPlainHttpToAnotherHostAreFlagged() {
    test:assertTrue(isCleartextRemote("http://agents.example.com/planner"));
    test:assertTrue(isCleartextRemote("HTTP://10.0.0.5:8080/planner"));
    test:assertTrue(isCleartextRemote("http://user:pw@agents.example.com"));
    test:assertFalse(isCleartextRemote("https://agents.example.com/planner"));
    test:assertFalse(isCleartextRemote("http://localhost:9090"));
    test:assertFalse(isCleartextRemote("http://default-default.am-gateway.localhost:19080/weather"));
    test:assertFalse(isCleartextRemote("http://127.0.0.1:8000"));
    test:assertFalse(isCleartextRemote("http://127.1.2.3/agent"));
    // A name that begins with 127. is a hostname, not a loopback address, and neither is a malformed address.
    test:assertTrue(isCleartextRemote("http://127.agent.example/planner"));
    test:assertTrue(isCleartextRemote("http://127.0.0.256/planner"));
    test:assertTrue(isCleartextRemote("http://127.0.0/planner"));
    test:assertFalse(isCleartextRemote("http://[::1]:8000/agent"));
}

@test:Config {groups: ["a2a"]}
function testA2aAbandonNoticeSaysWhetherTheCancellationWasConfirmed() {
    test:assertTrue(abandonNotice(true, "r", 60).endsWith("so it was cancelled."), abandonNotice(true, "r", 60));
    string unconfirmed = abandonNotice(false, "r", 60);
    test:assertTrue(unconfirmed.includes("did not confirm that it was cancelled"), unconfirmed);
    test:assertFalse(unconfirmed.includes("so it was cancelled"), unconfirmed);
}

@test:Config {groups: ["a2a"]}
function testA2aReadReturnsANewQuestionWhoseStatusEqualsTheOldOne() returns error? {
    A2aToolKit toolkit = check new (a2aFaultCard());
    // An agent that sets no message and no timestamp on its statuses: the second question's status equals the first.
    a2a:TaskStatus question = {state: a2a:TASK_STATE_INPUT_REQUIRED};
    a2a:Task old = {id: "t", contextId: "c", status: question};
    a2a:StreamResponse[] events = [
        old,
        <a2a:TaskStatusUpdateEvent>{taskId: "t", contextId: "c", status: {state: a2a:TASK_STATE_WORKING}},
        <a2a:TaskStatusUpdateEvent>{taskId: "t", contextId: "c", status: {state: a2a:TASK_STATE_INPUT_REQUIRED}}
    ];
    stream<a2a:StreamResponse, a2a:Error?> reply = events.toStream();
    A2aOutcome|a2a:Message|a2a:Error outcome = toolkit.read(reply, question);
    if outcome !is A2aOutcome {
        test:assertFail("expected the task, not a message or an error");
    }
    test:assertTrue(outcome.settled, "the new question is returned");
    test:assertEquals(outcome.task.status.state, a2a:TASK_STATE_INPUT_REQUIRED);

    // The old question alone, with nothing after it, is still not a new one.
    stream<a2a:StreamResponse, a2a:Error?> unchanged = [<a2a:StreamResponse>old].toStream();
    A2aOutcome|a2a:Message|a2a:Error stale = toolkit.read(unchanged, question);
    if stale !is A2aOutcome {
        test:assertFail("expected the task, not a message or an error");
    }
    test:assertFalse(stale.settled, "the old question is not settled");
}

// An empty request is not sent: it only checks on earlier requests, and with none running it is an error.
@test:Config {groups: ["a2a"]}
function testA2aEmptyRequestWithNothingRunningIsAnError() returns error? {
    A2aToolKit toolkit = check new (a2aFaultCard());
    string|error reply = a2aAsk(toolkit, "  ", "idle");
    test:assertTrue(reply is error && reply.message().includes("is empty"), reply is error ? reply.message() : reply);
}
