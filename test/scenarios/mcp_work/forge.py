"""The REST interface of GitHub, as much of it as the MCP server of GitHub asks for
to read a repository of two files, push a branch of its own, open a pull request and
comment on one.
In WireMock. The MCP server itself is the real one (compose.yaml)."""

import base64
import hashlib
import json

import server

KEY = "gho_standin"
OWNER, NAME = "shop", "prices"
REPOSITORY = f"/api/v3/repos/{OWNER}/{NAME}"
HEAD, TREE, NEW_TREE, COMMIT = "a" * 40, "c" * 40, "d" * 40, "e" * 40
BRANCH = "fix-total"
COMMENT = "http://code/pull/7#issuecomment-1"


def blob(text):
    data = text.encode()
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def stub(method, path, body, status=200):
    return {"priority": 5,
            "request": {"method": method, "urlPath": REPOSITORY + path,
                        "headers": {"authorization": {"equalTo": f"Bearer {KEY}"}}},
            "response": {"status": status, "jsonBody": body}}


def ref(branch, sha):
    return {"ref": f"refs/heads/{branch}", "object": {"type": "commit", "sha": sha}}


def files():
    for path, text in server.FILES.items():
        found = {"sha": blob(text), "size": len(text.encode()), "encoding": "base64",
                 "content": base64.b64encode(text.encode()).decode()}
        yield stub("GET", f"/contents/{path}",
                   {"type": "file", "name": path, "path": path, **found})
        yield stub("GET", f"/git/blobs/{found['sha']}", found)


def stubs():
    tree = [{"path": path, "mode": "100644", "type": "blob", "sha": blob(text)}
            for path, text in server.FILES.items()]
    return [
        *files(),
        stub("GET", "", {"name": NAME, "full_name": f"{OWNER}/{NAME}", "default_branch": "main"}),
        stub("GET", "/git/ref/heads/main", ref("main", HEAD)),
        stub("GET", f"/git/trees/{HEAD}", {"sha": HEAD, "truncated": False, "tree": tree}),
        stub("POST", "/git/refs", ref(BRANCH, HEAD), 201),
        stub("GET", f"/git/ref/heads/{BRANCH}", ref(BRANCH, HEAD)),
        stub("GET", f"/git/commits/{HEAD}", {"sha": HEAD, "tree": {"sha": TREE}}),
        stub("POST", "/git/trees", {"sha": NEW_TREE}, 201),
        stub("POST", "/git/commits", {"sha": COMMIT}, 201),
        stub("PATCH", f"/git/refs/heads/{BRANCH}", ref(BRANCH, COMMIT)),
        stub("POST", "/pulls", {"id": 1, "number": 7, "html_url": "http://code/pull/7"}, 201),
        stub("POST", "/issues/7/comments", {"id": 1, "html_url": COMMENT}, 201),
    ]


def writes(requests):
    """What changed something, from the journal of WireMock, the oldest first."""
    return [(entry["request"]["method"], entry["request"]["url"].removeprefix(REPOSITORY),
             json.loads(entry["request"]["body"]))
            for entry in reversed(requests)
            if entry["request"]["url"].startswith(REPOSITORY)
            and entry["request"]["method"] != "GET"]
