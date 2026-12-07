#!/usr/bin/env python3
"""Search public code for copies of this repository and report new ones.

Run weekly by .github/workflows/copy-watch.yml; docs/OWNERSHIP.md explains
the markings it looks for. Each query is one GitHub code search query. The
public canary is always searched. More queries, one per line, come from the
COPY_WATCH_TERMS environment variable (a repository secret, so the
fingerprints it lists are not advertised here). Every hit outside this
repository that no earlier copy-watch issue already lists goes into one new
issue labelled copy-watch.

Exit 0 when the run completed (with or without hits), 1 when a search or
issue call failed, so a broken token shows up as a red run, not as silence.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

CANARY = '"4ad5742e-da4b-46f7-bc16-4d05717e74d0"'
LABEL = "copy-watch"
API = "https://api.github.com"


def call(method, path, token, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(API + path, data=data, method=method)
    req.add_header("Authorization", "Bearer " + token)
    req.add_header("Accept", "application/vnd.github+json")
    req.add_header("X-GitHub-Api-Version", "2022-11-28")
    req.add_header("User-Agent", "ludo-copy-watch")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.loads(resp.read().decode() or "null")


def queries():
    out = [CANARY]
    for line in os.environ.get("COPY_WATCH_TERMS", "").splitlines():
        line = line.strip()
        if line and not line.startswith("#") and line not in out:
            out.append(line)
    return out


def search(query, token, repo):
    hits = []
    for page in (1, 2, 3):
        q = urllib.parse.urlencode({"q": query, "per_page": 100, "page": page})
        result = call("GET", "/search/code?" + q, token)
        items = result.get("items", [])
        for item in items:
            full = item["repository"]["full_name"]
            if full.lower() == repo.lower():
                continue
            hits.append({
                "repo": full,
                "fork": bool(item["repository"].get("fork")),
                "path": item["path"],
                "url": item["html_url"],
            })
        if len(items) < 100:
            break
        time.sleep(7)
    return hits


def known_urls(token, repo):
    seen = set()
    for page in range(1, 11):
        path = "/repos/%s/issues?labels=%s&state=all&per_page=100&page=%d" % (
            repo, LABEL, page)
        issues = call("GET", path, token)
        for issue in issues:
            for line in (issue.get("body") or "").splitlines():
                for word in line.split():
                    if word.startswith("https://github.com/"):
                        seen.add(word.strip("()<>"))
        if len(issues) < 100:
            break
    return seen


def main():
    token = os.environ.get("COPY_WATCH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    repo = os.environ.get("GITHUB_REPOSITORY", "sam27697/ludo")
    if not token:
        print("copy-watch: no token")
        return 1
    found = {}
    failed = []
    for i, query in enumerate(queries()):
        if i:
            time.sleep(7)
        try:
            hits = search(query, token, repo)
        except urllib.error.HTTPError as exc:
            failed.append("query %d: HTTP %s %s" % (i + 1, exc.code, exc.reason))
            continue
        print("copy-watch: query %d: %d hits outside %s" % (i + 1, len(hits), repo))
        for hit in hits:
            found.setdefault(hit["url"], dict(hit, query=i + 1))
    try:
        seen = known_urls(token, repo)
    except urllib.error.HTTPError as exc:
        print("copy-watch: listing issues failed: HTTP %s" % exc.code)
        return 1
    new = [h for url, h in sorted(found.items()) if url not in seen]
    if new:
        lines = [
            "The weekly copy watch found code outside this repository that",
            "carries this repository's canary or fingerprints. Each line is",
            "one file. Review it before acting: a hit can be a quotation that",
            "LICENSE section 2(c) allows.",
            "",
        ]
        for h in new:
            fork = " (GitHub fork)" if h["fork"] else ""
            lines.append("- %s%s, query %d: %s" % (h["repo"], fork, h["query"], h["url"]))
        title = "Copy watch: %d new match%s" % (len(new), "" if len(new) == 1 else "es")
        try:
            issue = call("POST", "/repos/%s/issues" % repo, token,
                         {"title": title, "body": "\n".join(lines), "labels": [LABEL]})
            print("copy-watch: opened %s" % issue["html_url"])
        except urllib.error.HTTPError as exc:
            print("copy-watch: opening the issue failed: HTTP %s" % exc.code)
            return 1
    else:
        print("copy-watch: nothing new")
    for line in failed:
        print("copy-watch: FAILED " + line)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
