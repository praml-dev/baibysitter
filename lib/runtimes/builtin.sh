#!/usr/bin/env bash

runtime_name() { :; }

runtime_require_available() {
    "$engine_command" info >/dev/null
}
