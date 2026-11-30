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

import ballerina/jballerina.java;

// This is same as the `Cloneable`, except that it does not include `error` type.
# Represents a non-error type that can be cloned.
public type Cloneable (any & readonly)|xml|Cloneable[]|map<Cloneable>|table<map<Cloneable>>;

# Represents the type of a value stored in the `Context` object.
public type ContextEntry Cloneable|isolated object {};

# Represents a contextual storage object used to pass additional data to tools during agent execution.
public isolated class Context {
    private final map<ContextEntry> entries = {};
    private final map<string> toolAccessToken = {};
    // Set only on the context of one agent run (see `forRun`): the context the run was given, whose entries and tool
    // tokens the run reads and writes. Only the session ID is the run's own.
    private Context? shared = ();
    private string? sessionId = ();

    // The ID of the session the agent is running in, as passed to `ai:Agent.run`, or `()` outside a run. Tools in
    // this module use it to keep per-conversation state apart, such as the conversation an `ai:A2aToolKit` holds with
    // a remote agent.
    isolated function getSessionId() returns string? {
        lock {
            return self.sessionId;
        }
    }

    // A context for one agent run. It reads and writes this context's entries and tool tokens and carries the run's
    // session ID, so the caller's context is never changed: runs that share it at the same time keep their session IDs
    // apart.
    isolated function forRun(string sessionId) returns Context {
        Context run = new;
        run.attach(self.sharedContext() ?: self, sessionId);
        return run;
    }

    private isolated function attach(Context shared, string sessionId) {
        lock {
            self.shared = shared;
            self.sessionId = sessionId;
        }
    }

    private isolated function sharedContext() returns Context? {
        lock {
            return self.shared;
        }
    }

    # Adds or updates an entry in the context.
    #
    # + key - Represents the entry key
    # + value - Represents the entry value
    public isolated function set(string key, ContextEntry value) {
        Context? shared = self.sharedContext();
        if shared is Context {
            shared.set(key, value);
            return;
        }
        if value is Cloneable {
            lock {
                self.entries[key] = value.clone();
            }
        } else {
            lock {
                self.entries[key] = value;
            }
        }
    }

    # Retrieves a value from the context by key. Panics if the key does not exist.
    #
    # + key - The key identifying the entry
    # + return - The value associated with the key
    public isolated function get(string key) returns ContextEntry {
        Context? shared = self.sharedContext();
        if shared is Context {
            return shared.get(key);
        }
        lock {
            Cloneable|isolated object {} value = self.entries.get(key);
            if value is Cloneable {
                return value.clone();
            }
            return value;
        }
    }

    # Checks if the context contains an entry for the given key.
    #
    # + key - The key to check
    # + return - `true` if the entry exists, otherwise `false`
    public isolated function hasKey(string key) returns boolean {
        Context? shared = self.sharedContext();
        if shared is Context {
            return shared.hasKey(key);
        }
        lock {
            return self.entries.hasKey(key);
        }
    }

    # Returns all the keys currently stored in the context.
    #
    # + return - An array of all entry keys
    public isolated function keys() returns string[] {
        Context? shared = self.sharedContext();
        if shared is Context {
            return shared.keys();
        }
        lock {
            return self.entries.keys().clone();
        }
    }

    # Associates an access token with a specific tool.
    #
    # + toolName - The name of the tool
    # + accessToken - The access token to be stored for the tool
    isolated function setAccessToken(string toolName, string accessToken) {
        Context? shared = self.sharedContext();
        if shared is Context {
            shared.setAccessToken(toolName, accessToken);
            return;
        }
        lock {
            self.toolAccessToken[toolName] = accessToken;
        }
    }

    # Retrieves the access token associated with the specified tool.
    #
    # + toolName - The name of the tool
    # + return - The access token associated with the tool
    public isolated function getAccessToken(string toolName) returns string|error {
        Context? shared = self.sharedContext();
        if shared is Context {
            return shared.getAccessToken(toolName);
        }
        lock {
            if (self.toolAccessToken.hasKey(toolName)) {
                return self.toolAccessToken.get(toolName);
            }
            return error(string `Access token not found for tool '${toolName}'.`);
        }
    }

    # Retrieves and casts a value from the context to the specified type.
    #
    # + key - The key identifying the entry
    # + targetType - The expected type of the entry
    # + return - The casted value or an error if the entry is missing or of the wrong type
    public isolated function getWithType(string key, typedesc<ContextEntry> targetType = <>)
    returns targetType|Error = @java:Method {
        'class: "io.ballerina.stdlib.ai.Context"
    } external;

    // Reads an entry under the lock and clones it when it is `Cloneable`, as `get` does.
    // Used by the native implementation of `getWithType`.
    isolated function getEntry(string key) returns ContextEntry|Error {
        Context? shared = self.sharedContext();
        if shared is Context {
            return shared.getEntry(key);
        }
        lock {
            if !self.entries.hasKey(key) {
                return error Error(string `no member found for key: ${key}`);
            }
            Cloneable|isolated object {} value = self.entries.get(key);
            if value is Cloneable {
                return value.clone();
            }
            return value;
        }
    }

    # Removes the entry associated with the given key. Panics if the key does not exist.
    #
    # + key - The key identifying the entry to remove
    public isolated function remove(string key) {
        Context? shared = self.sharedContext();
        if shared is Context {
            shared.remove(key);
            return;
        }
        lock {
            ContextEntry|error err = trap self.entries.remove(key);
            if err is error {
                panic err;
            }
        }
    }
}
