"""Edit CLIProxyAPI v8 management scalars without reserializing the config."""

import re
import sys
import uuid
from pathlib import Path

import bcrypt
import yaml

STR = "tag:yaml.org,2002:str"
BOOL = "tag:yaml.org,2002:bool"
INT = "tag:yaml.org,2002:int"
BCRYPT = re.compile(r"\$2[aby]\$\d{2}\$[./A-Za-z0-9]{53}")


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


def management_fields(source):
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
    identity = string(server["server-id"])
    # The pinned server normally persists this on startup. Don't trigger a rewrite.
    if uuid.UUID(identity).int == 0 or str(uuid.UUID(identity)) != identity:
        raise ValueError
    for parent, key in ((server, "tls"), (fields, "home")):
        if key in parent:
            enabled = mapping(parent[key]).get("enable" if key == "tls" else "enabled")
            if enabled is not None and boolean(enabled) != "false":
                raise ValueError

    management = mapping(fields["management"])
    remote = management["allow-remote"]
    secret = management["secret-key"]
    panel = management["disable-control-panel"]
    old = string(secret)
    if old and not BCRYPT.fullmatch(old):
        raise ValueError
    boolean(remote)
    boolean(panel)
    if any(node.start_mark.line != node.end_mark.line for node in (remote, secret, panel)):
        raise ValueError
    return remote, secret, panel


def main():
    mode, filename = sys.argv[1:]
    try:
        # Preserve every byte outside the two scalar spans, including CRLF and comments.
        source = Path(filename).read_bytes().decode("utf-8")
        remote, secret, panel = management_fields(source)
        if mode == "check":
            print(remote.value)
        elif mode == "render":
            password = sys.stdin.buffer.readline().removesuffix(b"\n")
            if not 1 <= len(password) <= 72:
                raise ValueError
            hashed = bcrypt.hashpw(password, bcrypt.gensalt(rounds=10)).decode("ascii")
            spans = [(remote, "true"), (secret, f'"{hashed}"'), (panel, "false")]
            for node, value in sorted(spans, key=lambda span: span[0].start_mark.index, reverse=True):
                source = source[:node.start_mark.index] + value + source[node.end_mark.index:]
            sys.stdout.buffer.write(source.encode("utf-8"))
        else:
            raise ValueError
    except (KeyError, ValueError, OSError, yaml.YAMLError, RecursionError):
        # YAML diagnostics can contain the source line (including credentials).
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
