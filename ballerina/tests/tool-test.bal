import ballerina/test;

@test:Config {}
function testResolveSchema() {

    ObjectInputSchema inputSchema = {
        'type: OBJECT,
        required: ["queryParams", "path"],
        properties: {
            path: {
                'const: "customsearch/v1"
            },
            queryParams: {
                'type: OBJECT,
                properties: {
                    q: {
                        'type: STRING,
                        default: "AIzaSyAYFLQpxzp5XlQGkAR8URuBJGr9YiiZyIU"
                    },
                    cx: {
                        'type: STRING,
                        default: "d60e6379e9234405a"
                    },
                    key: {
                        'type: STRING,
                        description: "the search query"

                    }
                }
            }
        }
    };

    map<json>|json[]? resolvedSchema = resolveSchema(inputSchema);

    if resolvedSchema !is map<json> {
        test:assertFail("resolveSchema output is not a map<json>");
    }

    test:assertEquals(resolvedSchema, {
                                          path: "customsearch/v1",
                                          queryParams: {
                                              q: "AIzaSyAYFLQpxzp5XlQGkAR8URuBJGr9YiiZyIU",
                                              cx: "d60e6379e9234405a"
                                          }
                                      });

    test:assertEquals(inputSchema, {
                                       'type: OBJECT,
                                       required: ["queryParams"],
                                       properties: {
                                           queryParams: {
                                               'type: OBJECT,
                                               properties: {
                                                   q: {
                                                       'type: STRING,
                                                       default: "AIzaSyAYFLQpxzp5XlQGkAR8URuBJGr9YiiZyIU"
                                                   },
                                                   cx: {
                                                       'type: STRING,
                                                       default: "d60e6379e9234405a"
                                                   },
                                                   key: {
                                                       'type: STRING,
                                                       description: "the search query"

                                                   }
                                               }
                                           }
                                       }
                                   });

}

@test:Config {}
function testExecuteSuccessfulOutput() returns error? {
    ToolConfig sendEmailTool = {
        name: "Send mail",
        description: "useful to send emails to a given recipient",
        parameters: {
            properties: {
                'input: {
                    properties: {
                        senderEmail: {'const: "ballerina@email.com"},
                        messageRequest: {
                            properties: {
                                to: {
                                    items: {'type: STRING}
                                },
                                subject: {'type: STRING},
                                body: {
                                    'type: STRING,
                                    format: "text/html"
                                }
                            }
                        }
                    }
                }
            }
        },
        caller: sendMail
    };
    LlmToolResponse sendMailInput = {
        name: "Send_mail",
        arguments: {
            input: {
                senderEmail: "ballerina@email.com",
                messageRequest: {
                    to: ["alica@wso2.com"],
                    subject: "Greetings Alica!",
                    body: "<h1>Hi Alica</h1><p>Welcome to ai module Alica</p>"
                }
            }
        }
    };
    ToolStore toolStore = check new (sendEmailTool);
    ToolOutput output = check toolStore.execute(sendMailInput);
    if output.value is error {
        test:assertFail("tool execution output is an error");
    }
}

@test:Config {}
function testExecuteErrorOutput() returns error? {
    ToolConfig sendEmailTool = {
        name: "Send mail",
        description: "useful to send emails to a given recipient",
        parameters: {
            properties: {
                'input: {
                    properties: {
                        senderEmail: {'const: "test@email.com"},
                        messageRequest: {
                            properties: {
                                to: {
                                    items: {'type: STRING}
                                },
                                subject: {'type: STRING},
                                body: {
                                    'type: STRING,
                                    format: "text/html"
                                }
                            }
                        }
                    }
                }
            }
        },
        caller: sendMail
    };
    LlmToolResponse sendMailInput = {
        name: "Send_mail",
        arguments: {
            input: {
                messageRequest: {
                    to: ["alica@wso2.com"],
                    subject: "Greetings Alica!",
                    body: "<h1>Hi Alica</h1><p>Welcome to ai module Alica</p>"
                }
            }
        }
    };
    ToolStore toolStore = check new (sendEmailTool);
    ToolOutput output = check toolStore.execute(sendMailInput);
    if output.value !is error {
        test:assertFail("tool execution output is not an error");
    }
}

@test:Config {}
function testExecutionError() returns error? {
    ToolConfig sendEmailTool = {
        name: "Send mail",
        description: "useful to send emails to a given recipient",
        parameters: {
            properties: {
                'input: {
                    properties: {
                        senderEmail: {'const: "ballerina@email.com"},
                        messageRequest: {
                            properties: {
                                to: {
                                    items: {'type: STRING}
                                },
                                subject: {'type: STRING},
                                body: {
                                    'type: STRING,
                                    format: "text/html"
                                }
                            }
                        }
                    }
                }
            }
        },
        caller: sendMail
    };
    LlmToolResponse sendMailInput = {
        name: "Send_mail",
        arguments: {
            input: {
                messageRequest: {
                    to: "alica@wso2.com", // errornous generation
                    subject: "Greetings Alica!",
                    body: "<h1>Hi Alica</h1><p>Welcome to ai module Alica</p>"
                }
            }
        }
    };
    ToolStore toolStore = check new (sendEmailTool);
    ToolOutput output = check toolStore.execute(sendMailInput);
    if output.value !is error {
        test:assertFail("tool execution should return an error, yet it is succesfull");
    }
}

@test:Config {}
function testToolWithDefaultParameters() returns error? {
    ToolConfig testToolConfig = {
        name: "testTool",
        description: "testTool",
        parameters: {
            properties: {
                a: {'type: STRING},
                b: {'type: STRING},
                c: {'type: STRING}
            },
            required: ["a"]
        },
        caller: testTool
    };
    LlmToolResponse testToolInput = {
        name: "testTool",
        arguments: {
            a: "required",
            c: "override"
        }
    };
    ToolStore toolStore = check new (testToolConfig);
    ToolOutput output = check toolStore.execute(testToolInput);
    test:assertEquals(output.value, "required default-one override");
}

@test:Config {}
function testExecutionPanicError() returns error? {
    ToolConfig sendEmailTool = {
        name: "testToolPanic",
        description: "testToolPanic",
        parameters: {
            properties: {
                data: {'type: STRING}
            },
            required: ["data"]
        },
        caller: testToolPanic
    };
    LlmToolResponse sendMailInput = {
        name: "testToolPanic",
        arguments: {
            input: {
                messageRequest: {
                    data: "test"
                }
            }
        }
    };
    ToolStore toolStore = check new (sendEmailTool);
    ToolOutput|Error output = toolStore.execute(sendMailInput);
    if output !is Error {
        test:assertFail("tool execution should failed with erronous generation, yet it is succesfull");
    }
}

@test:Config
isolated function testInitializingToolStoreWithoutNoTools() returns error? {
    ToolStore toolStore = check new ();
    test:assertEquals(toolStore.tools.toArray().length(), 0);
}

@test:Config
isolated function testToolExecutionWithEmptyQueryRecordParam() returns error? {
    HttpTool httpGet =
        {
        name: "httpGet",
        path: "/example-get",
        method: GET,
        description: "test HTTP GET tool",
        parameters: {
            "location": {
                description: "location to get",
                location: QUERY,
                required: true,
                schema: {
                    'type: OBJECT,
                    properties: {
                        "street": {
                            'type: STRING,
                            description: "location to get"
                        },
                        "city": {
                            'type: STRING,
                            description: "location to get"
                        }
                    }
                }
            }
        }
    };
    map<json> parameters = {
        "name": "httpGet",
        "arguments": {
            "httpInput": {
                "parameters": {
                    "location": {}
                }
            }
        }
    };
    string _ = check getParamEncodedPath(httpGet, parameters);
}

isolated function getPathParamTool(string path = "/users/{id}/profile") returns HttpTool => {
    name: "getProfile",
    path,
    method: GET,
    description: "test HTTP GET tool with a path parameter",
    parameters: {
        "id": {
            description: "user id",
            location: PATH,
            required: true,
            schema: {'type: STRING}
        },
        "verbose": {
            description: "verbose output",
            location: QUERY,
            schema: {'type: STRING}
        }
    }
};

@test:Config {
    dataProvider: pathParamInjectionDataProvider
}
isolated function testPathParamValuesArePercentEncoded(string id, string expectedPath) returns error? {
    string path = check getParamEncodedPath(getPathParamTool(), {"id": id, "verbose": "false"});
    test:assertEquals(path, expectedPath);
}

isolated function pathParamInjectionDataProvider() returns [string, string][] => [
    ["alice", "/users/alice/profile?verbose=false"],
    ["alice#", "/users/alice%23/profile?verbose=false"],
    ["alice?x=", "/users/alice%3Fx%3D/profile?verbose=false"],
    ["alice?verbose=true&admin=true", "/users/alice%3Fverbose%3Dtrue%26admin%3Dtrue/profile?verbose=false"],
    ["alice/settings", "/users/alice%2Fsettings/profile?verbose=false"],
    ["../../admin/keys", "/users/..%2F..%2Fadmin%2Fkeys/profile?verbose=false"],
    ["a b+c", "/users/a%20b%2Bc/profile?verbose=false"],
    ["a.b", "/users/a.b/profile?verbose=false"]
];

@test:Config
isolated function testPathParamArrayValuesArePercentEncoded() returns error? {
    string path = check getParamEncodedPath(getPathParamTool("/users/{id}"), {"id": ["a/b", "c?d"]});
    test:assertEquals(path, "/users/a%2Fb,c%3Fd");
}

@test:Config
isolated function testPathParamDotSegmentsAreRejected() {
    foreach string id in [".", ".."] {
        string|error path = getParamEncodedPath(getPathParamTool(), {"id": id});
        test:assertTrue(path is ToolInvalidInputError, string `expected an error for '${id}', found: ${path is string ? path : ""}`);
    }
}

@test:Config
isolated function testPathParamObjectValuesArePercentEncoded() returns error? {
    string path = check getParamEncodedPath(getPathParamTool("/users/{id}"), {"id": {"a/b": "c#d"}});
    test:assertEquals(path, "/users/a%2Fb,c%23d");
}

@test:Config
isolated function testPathParamNestedValuesAreRejected() {
    string|error path = getParamEncodedPath(getPathParamTool("/users/{id}"), {"id": [["nested"]]});
    test:assertTrue(path is UnsupportedSerializationError);
}
