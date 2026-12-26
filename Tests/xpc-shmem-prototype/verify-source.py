from pathlib import Path

root = Path(__file__).resolve().parent
envelope = (root / "ZNXPCShmemEnvelope.m").read_text()
protocol = (root / "ZNXPCShmemProbeProtocol.h").read_text()
service = (root / "ZNXPCShmemProbeService.m").read_text()
readme = (root / "README.md").read_text()

required_envelope = (
    "NSSecureCoding",
    "isKindOfClass:[NSXPCCoder class]",
    "XPC_TYPE_SHMEM",
    "xpc_retain(sharedMemoryObject)",
    "xpc_shmem",
    "decodeObjectOfClass:[NSUUID class]",
    "byteLength > ZNXPCShmemMaximumBytes",
)
for marker in required_envelope:
    assert marker in envelope or marker in (root / "ZNXPCShmemEnvelope.h").read_text(), marker

assert "setClasses:[NSSet setWithObject:[ZNXPCShmemEnvelope class]]" in service
assert "decodeXPCObjectOfType:XPC_TYPE_SHMEM" in envelope
assert "xpc_shmem_map" in service
assert "memcmp(bytes, ZNXPCShmemProbeInput" in service
assert "memcpy(bytes + mappedLength - sizeof(ZNXPCShmemProbeOutput)" in service
assert "munmap(mappedRegion, mappedLength)" in service
assert "reply(success" in service
assert "not been added to an Xcode target, compiled, run on a device" in readme
assert "same-process unit test is not an acceptable substitute" in readme

print("PASS: XPC shmem probe source invariants; runtime/build remain NOT VERIFIED.")
