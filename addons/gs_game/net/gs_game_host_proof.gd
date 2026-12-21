class_name GSGameHostProof
extends RefCounted

## Proves to a server process this game started for itself (hosted solo) that the client joining over loopback is the one that started it.
##
## The parent makes a secret per launch and passes it in the child's environment, which other accounts cannot read and no process list or log shows. The child takes it once and clears it. The client sends it with its workbench ask ([member GSGameWorkbenchRemoteClient.proof]); [GSGameWorkbenchRemote] compares it and gives that one session every workbench flag. Never log it.

const ENV := "GS_HOST_PROOF"
const BYTES := 24


## Starts the server process with a fresh secret. Returns {pid, proof}; pid is -1 when it did not start.
static func start_process(path: String, args: PackedStringArray) -> Dictionary[String, Variant]:
	var proof := Crypto.new().generate_random_bytes(BYTES).hex_encode()
	OS.set_environment(ENV, proof)
	var pid := OS.create_process(path, args)
	OS.unset_environment(ENV)
	return {"pid": pid, "proof": proof if pid > 0 else ""}


## The secret this process was started with, once; "" when there is none. Clears it, so no process started later inherits it.
static func take() -> String:
	var proof := OS.get_environment(ENV)
	OS.unset_environment(ENV)
	return proof if proof.length() == BYTES * 2 else ""


## Compares without stopping at the first difference. An empty [param expected] matches nothing.
static func matches(expected: String, given: String) -> bool:
	if expected.is_empty():
		return false
	return Crypto.new().constant_time_compare(expected.sha256_buffer(), given.sha256_buffer())
