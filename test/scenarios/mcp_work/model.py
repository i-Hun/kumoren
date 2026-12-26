"""The model of the scenario: a fixed next call for each result that it sees."""

import json

PROJECT = "shop/prices"
# Written by the model, run in the sandbox.
ASK_FOR_FILES = f"""
import json
with open("read.jsonl", "w") as calls:
    for path in ("price.py", "test_price.py"):
        calls.write(json.dumps({{"tool": "code/get_repository_file", "arguments": {{
            "project_id": "{PROJECT}", "file_path": path}}}}) + "\\n")
"""
REPAIR = f"""
import json, pathlib, subprocess, sys
for path, line in zip(("price.py", "test_price.py"), open("files.jsonl")):
    pathlib.Path(path).write_text(json.loads(line)["answer"])
def passes():
    return subprocess.run([sys.executable, "-B", "test_price.py"]).returncode == 0
assert not passes()
source = pathlib.Path("price.py")
source.write_text(source.read_text().replace(" - 1", ""))
assert passes()
commit = {{"project_id": "{PROJECT}", "branch": "fix-total", "start_branch": "main",
          "commit_message": "Count every price", "actions": [
              {{"action": "update", "file_path": "price.py", "content": source.read_text()}}]}}
request = {{"project_id": "{PROJECT}", "source_branch": "fix-total", "target_branch": "main",
           "title": "Count every price"}}
tests = {{"project_id": "{PROJECT}", "ref": "fix-total"}}
slow = {{"while": {{"/status": ["running"]}}, "minutes": 5, "expect": {{"/status": "success"}}}}
note = {{"project_id": "{PROJECT}", "merge_request_iid": "IID", "body": "Ready: URL"}}
with open("change.jsonl", "w") as calls:
    for tool, arguments, more in (
            ("add_commit", commit, {{}}), ("save_merge_request", request, {{}}),
            ("get_pipeline", tests, slow),
            ("create_note", note, {{"with": {{"IID": "2/iid", "URL": "2/web_url"}}}})):
        calls.write(json.dumps({{"tool": "code/" + tool, "arguments": arguments, **more}}) + "\\n")
print("repaired and", "tested")
"""


FORGE = {"owner": "shop", "repo": "prices"}
ASK_FOR_FILES_OF_FORGE = f"""
import json
with open("read.jsonl", "w") as calls:
    for path in ("price.py", "test_price.py"):
        calls.write(json.dumps({{"tool": "forge/get_file_contents", "arguments": {{
            **{FORGE}, "path": path}}}}) + "\\n")
"""
# This server puts a line about the file above its text.
REPAIR_OF_FORGE = f"""
import json, pathlib, subprocess, sys
for path, line in zip(("price.py", "test_price.py"), open("files.jsonl")):
    pathlib.Path(path).write_text(json.loads(line)["answer"].split("\\n", 1)[1])
def passes():
    return subprocess.run([sys.executable, "-B", "test_price.py"]).returncode == 0
assert not passes()
source = pathlib.Path("price.py")
source.write_text(source.read_text().replace(" - 1", ""))
assert passes()
branch = {{**{FORGE}, "branch": "fix-total", "from_branch": "main"}}
push = {{**{FORGE}, "branch": "fix-total", "message": "Count every price",
        "files": [{{"path": "price.py", "content": source.read_text()}}]}}
request = {{**{FORGE}, "head": "fix-total", "base": "main", "title": "Count every price"}}
with open("change.jsonl", "w") as calls:
    for tool, arguments in (("create_branch", branch), ("push_files", push),
                            ("create_pull_request", request)):
        calls.write(json.dumps({{"tool": "forge/" + tool, "arguments": arguments}}) + "\\n")
print("repaired and", "tested")
"""


def python(script):
    return "bash", {"command": f"python3 - <<'END'\n{script}\nEND"}


def many(calls, answers, in_order):
    return "call_tools", {"calls": calls, "answers": answers, "in_order": in_order}


# What the last result has to hold, and the next call.
STEPS = [
    ("", "find_tools", {"text": "files of a repository"}),
    ("code/list_repository_tree: ", "call_tool",
     {"tool": "code/list_repository_tree", "arguments": {"project_id": PROJECT}}),
    ("test_price.py", *python(ASK_FOR_FILES)),
    ("", *many("read.jsonl", "files.jsonl", False)),
    ("2 calls, 0 of them with an error, 0 with an unknown outcome. The answers are in files.jsonl",
     *python(REPAIR)),
    ("repaired and tested", *many("change.jsonl", "changed.jsonl", False)),
]
END = "4 calls, 0 of them with an error, 0 with an unknown outcome. The answers are in changed.jsonl"


FORGE_STEPS = [
    ("", "find_tools", {"text": "contents of a file in a GitHub repository"}),
    ("forge/get_file_contents", *python(ASK_FOR_FILES_OF_FORGE)),
    ("", *many("read.jsonl", "files.jsonl", False)),
    ("2 calls, 0 of them with an error, 0 with an unknown outcome. The answers are in files.jsonl",
     *python(REPAIR_OF_FORGE)),
    ("repaired and tested", *many("change.jsonl", "changed.jsonl", True)),
]
FORGE_END = "3 calls, 0 of them with an error, 0 with an unknown outcome. The answers are in changed.jsonl"


# A review of a pull request that an event of the forge started.
REVIEW = "The total leaves out the last price."
REVIEW_STEPS = [
    ("", "find_tools", {"text": "add a comment to a GitHub pull request"}),
    ("forge/add_issue_comment", "call_tool", {"tool": "forge/add_issue_comment", "arguments": {
        **FORGE, "issue_number": 7, "body": REVIEW}}),
]
REVIEW_END = "issuecomment-1"


def script(question, steps=STEPS, end=END, answer="The fix is in !7."):
    """Each call is made after the one before it and not again."""
    stubs = []
    for number, (seen, tool, arguments) in enumerate(steps, 1):
        call = {"id": f"step-{number}", "type": "function", "function": {
            "name": tool, "arguments": json.dumps(arguments)}}
        stubs.append(stub(question, number, seen, {"content": "", "tool_calls": [call]}))
    return [*stubs, stub(question, len(steps) + 1, end, {"content": answer})]


def stub(question, number, seen, message):
    patterns = [{"contains": text} for text in (question, seen) if text]
    if number > 1:
        patterns.append({"contains": f"step-{number - 1}"})
    patterns.append({"doesNotMatch": f"(?s).*step-{number}.*"})
    return {
        "priority": 1,
        "request": {"method": "POST", "urlPath": "/v1/chat/completions",
                    "bodyPatterns": patterns},
        "response": {
            "status": 200, "headers": {"content-type": "application/json"},
            "jsonBody": {"model": "synthetic-model",
                         "choices": [{"message": {"role": "assistant", **message}}],
                         "usage": {"prompt_tokens": 100, "completion_tokens": 10}}},
    }
