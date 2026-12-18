extends Node
## Server address selection (Network.gd) as a pure, unit-testable function.
##
## Rules, first match wins (docs/environments.md):
##   1. explicit override  --server=… / TANDORA_SERVER_URL
##   2. feature tag `local` -> loopback (plain ws)
##   3. feature tag `dev`   -> staging (builds of the default branch)
##   4. otherwise           -> release server
##
## Keeping this free of autoload/engine state is what lets
## tests/test_server_address_selection.gd cover all four branches; the feature
## booleans are passed in rather than read from OS.
##
## Referenced by Network.gd as `const ServerAddress = preload(...)` rather than a
## global class_name, so headless `-s` runs work without an import pass rebuilding
## the global class cache.

const PROD_ADDRESS := "tandoraserver.nuclearquads.com"
# The dev stack's nginx serves the site and proxies websockets on /ws, so the
# staging build needs the path (Godot's WS server ignores it, but the proxy
# route requires it).
const DEV_ADDRESS := "tandora-dev.nuclearquads.com/ws"

const SCHEME_WS := "ws://"
const SCHEME_WSS := "wss://"


## Returns { source: String, address: String, wss: bool } where `address` is
## what Network.gd appends to its own scheme (no ws:// prefix).
static func resolve(override: String, has_local_feature: bool, has_dev_feature: bool, loopback_port: int) -> Dictionary:
	if override != "":
		var host: String = strip_scheme(override)
		return {
			"source": "override",
			"address": host,
			"wss": override_wants_tls(override, host),
		}
	if has_local_feature:
		return {"source": "local", "address": "127.0.0.1:%d" % loopback_port, "wss": false}
	if has_dev_feature:
		return {"source": "dev", "address": DEV_ADDRESS, "wss": true}
	return {"source": "release", "address": PROD_ADDRESS, "wss": true}


static func strip_scheme(url: String) -> String:
	if url.begins_with(SCHEME_WSS):
		return url.trim_prefix(SCHEME_WSS)
	return url.trim_prefix(SCHEME_WS)


## Explicit scheme wins. With no scheme, loopback/RFC1918 hosts default to plain
## ws (that is what a local or LAN test server speaks); everything else gets TLS.
static func override_wants_tls(override: String, host: String) -> bool:
	if override.begins_with(SCHEME_WSS):
		return true
	if override.begins_with(SCHEME_WS):
		return false
	return not is_plain_ws_host(host)


static func is_plain_ws_host(host: String) -> bool:
	for prefix in ["127.", "localhost", "::1", "192.168.", "10.", "172."]:
		if host.begins_with(prefix):
			return true
	return false
