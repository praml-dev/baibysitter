"""Edit CLIProxyAPI v8 settings without reserializing the config."""

import json
import re
import secrets
import sys
import uuid
from pathlib import Path

import yaml

STR = "tag:yaml.org,2002:str"
BOOL = "tag:yaml.org,2002:bool"
INT = "tag:yaml.org,2002:int"


def mapping(node):
    if not isinstance(node, yaml.MappingNode):
        raise ValueError
    fields = {}
    for key, value in node.value:
        string(key)
        if key.value in fields or key.value == "<<":
            raise ValueError
        fields[key.value] = value
    return fields


def scalar(node, tag):
    if not isinstance(node, yaml.ScalarNode) or node.tag != tag:
        raise ValueError
    return node.value


def string(node):
    return scalar(node, STR)


def boolean(node):
    value = scalar(node, BOOL)
    if value not in ("true", "false"):
        raise ValueError
    return value


def validate_keys(node):
    if isinstance(node, yaml.MappingNode):
        for value in mapping(node).values():
            validate_keys(value)
    elif isinstance(node, yaml.SequenceNode):
        for value in node.value:
            validate_keys(value)


def config_fields(source):
    unsupported = (yaml.AliasToken, yaml.AnchorToken, yaml.TagToken, yaml.DirectiveToken)
    if any(isinstance(token, unsupported) for token in yaml.scan(source)):
        raise ValueError
    root = yaml.compose(source)  # Requires a single document.
    validate_keys(root)
    fields = mapping(root)
    if fields.keys() & {"remote-management", "host", "port", "tls", "auth-dir"}:
        raise ValueError  # Refuse mixed legacy/current settings.
    server = mapping(fields["server"])
    if (
        scalar(server["port"], INT) != "8317"
        or string(server["host"]) not in ("", "0.0.0.0")
        or string(mapping(fields["oauth"])["auth-dir"]) != "/data/auth"
    ):
        raise ValueError
    # The pinned server persists server-id on startup; fresh config can be edited first.
    if "server-id" in server:
        identity = string(server["server-id"])
        if uuid.UUID(identity).int == 0 or str(uuid.UUID(identity)) != identity:
            raise ValueError
    for parent, key in ((server, "tls"), (fields, "home")):
        if key in parent:
            enabled = mapping(parent[key]).get("enable" if key == "tls" else "enabled")
            if enabled is not None and boolean(enabled) != "false":
                raise ValueError

    return fields


def management_fields(source):
    management = mapping(config_fields(source)["management"])
    remote = management["allow-remote"]
    secret = management["secret-key"]
    panel = management["disable-control-panel"]
    string(secret)
    boolean(remote)
    boolean(panel)
    if any(node.start_mark.line != node.end_mark.line for node in (remote, secret, panel)):
        raise ValueError
    return remote, secret, panel


WORKSPACE_ID = r"[0-9a-f]{64}"
WORKSPACE_NAME = r"[a-zA-Z0-9][a-zA-Z0-9_.-]*"
WORKSPACE_KEY = re.compile(rf"b9r-ws\.({WORKSPACE_NAME})\.({WORKSPACE_ID})\.[0-9a-f]{{64}}")


def workspace_edit(source, mode, inventory, target):
    fields = config_fields(source)
    if "api-keys" in fields and not isinstance(fields["api-keys"], yaml.MappingNode):
        raise ValueError  # An ambiguous legacy inference allowlist.
    seq = mapping(fields["access"])["api-keys"]
    if not isinstance(seq, yaml.SequenceNode):
        raise ValueError
    entries = [(node, string(node).strip()) for node in seq.value]
    # Never remove the last independent key (an empty allowlist disables auth).
    if not any(key and not WORKSPACE_KEY.fullmatch(key) for _, key in entries):
        raise ValueError

    present = {}
    eligible = {}
    for row in inventory.splitlines():
        workspace_id, name, running = row.split()
        if not re.fullmatch(WORKSPACE_ID, workspace_id) or not re.fullmatch(WORKSPACE_NAME, name):
            raise ValueError
        present[workspace_id] = name
        if running == "true":
            eligible[workspace_id] = name
        elif running != "false":
            raise ValueError

    keep = {}
    removed = set()
    edited = []
    for node, key in entries:
        match = WORKSPACE_KEY.fullmatch(key)
        if not match:
            continue
        workspace_id = match[2]
        if (
            (mode == "sync" and workspace_id not in present)
            or (mode == "issue" and match[1] == present[target] and workspace_id != target)
            or (mode == "revoke" and workspace_id == target)
        ):
            removed.add(key)
            edited.append(node)
        elif workspace_id in keep:
            if mode != "sync" and workspace_id != target:
                continue
            if key != keep[workspace_id]:
                raise ValueError  # Do not silently rotate an ambiguous credential.
            edited.append(node)
        else:
            keep[workspace_id] = key

    issued = {}
    added = []
    if mode != "revoke":
        for workspace_id in (eligible if mode == "sync" else [target]):
            key = keep.get(workspace_id)
            if not key:
                key = f"b9r-ws.{eligible[workspace_id]}.{workspace_id}.{secrets.token_hex(32)}"
                added.append(key)
            issued[workspace_id] = key

    if added or edited:
        if seq.flow_style:
            # Replace only the sequence span; never consume flow-list comments.
            start, end = seq.start_mark.index, seq.end_mark.index
            if "#" in source[start:end]:
                raise ValueError
            items = [source[n.start_mark.index:n.end_mark.index] for n, _ in entries if n not in edited]
            source = source[:start] + "[" + ", ".join(items + added) + "]" + source[end:]
        else:
            lines = source.splitlines(keepends=True)
            remove_lines = set()
            for node in edited:
                start, end = node.start_mark, node.end_mark
                if start.line != end.line or not re.fullmatch(r" *- +", lines[start.line][:start.column]):
                    raise ValueError
                if lines[end.line][end.column:].strip():
                    raise ValueError  # Do not discard an operator's inline comment.
                remove_lines.add(start.line)
            first = seq.value[0].start_mark
            indent = re.fullmatch(r"( *)- +", lines[first.line][:first.column])[1]
            newline = "\r\n" if lines[first.line].endswith("\r\n") else "\n"
            additions = "".join(f"{indent}- {key}{newline}" for key in added)
            source = "".join((additions if i == first.line else "") + ("" if i in remove_lines else line)
                             for i, line in enumerate(lines))
        # Reparse and verify precisely the expected list (including manual entries).
        actual = mapping(config_fields(source)["access"])["api-keys"]
        wanted = sorted([key for node, key in entries if node not in edited] + added)
        if sorted(string(node).strip() for node in actual.value) != wanted:
            raise ValueError

    return source, issued, [(200, key) for key in added] + [(401, key) for key in sorted(removed)]


def main():
    mode, filename, *args = sys.argv[1:]
    try:
        # Preserve bytes outside the edited spans, including CRLF and comments.
        source = Path(filename).read_bytes().decode("utf-8")
        if mode in ("sync", "issue", "revoke"):
            inventory, target, records, probes = args
            source, issued, checks = workspace_edit(source, mode, Path(inventory).read_text(), target)
            Path(records).write_text("".join(f"{identity} {key}\n" for identity, key in issued.items()))
            Path(probes).write_text(f"{len(checks)}\n" + "".join(f"{code} {key}\n" for code, key in checks))
            sys.stdout.buffer.write(source.encode("utf-8"))
            return 0
        if mode == "client-key":
            fields = config_fields(source)
            api_keys = mapping(fields["access"])["api-keys"]
            if not isinstance(api_keys, yaml.SequenceNode):
                raise ValueError
            key = next((string(node).strip() for node in api_keys.value if string(node).strip()), "")
            if not key:
                raise ValueError
            print(key)
            return 0
        remote, secret, panel = management_fields(source)
        if mode == "check":
            print(remote.value)
        elif mode == "management-status":
            print("enabled" if string(secret) else "disabled")
        elif mode == "management":
            password = sys.stdin.buffer.readline().removesuffix(b"\n")
            if len(password) > 72 or any(byte < 32 or byte > 126 for byte in password):
                raise ValueError
            if password and (password.startswith(b" ") or password.endswith(b" ")):
                raise ValueError
            if password:
                # CLIProxyAPI hashes the plaintext and writes it back on reload.
                spans = [(remote, "true"), (secret, json.dumps(password.decode("ascii"))), (panel, "false")]
            else:
                spans = [(remote, "false"), (secret, '""'), (panel, "true")]
            for node, value in sorted(spans, key=lambda span: span[0].start_mark.index, reverse=True):
                source = source[:node.start_mark.index] + value + source[node.end_mark.index:]
            sys.stdout.buffer.write(source.encode("utf-8"))
        else:
            raise ValueError
    except (AttributeError, IndexError, KeyError, TypeError, ValueError, OSError, yaml.YAMLError, RecursionError):
        # YAML diagnostics can contain the source line (including credentials).
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
