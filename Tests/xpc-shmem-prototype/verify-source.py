from pathlib import Path

root = Path(__file__).resolve().parent
header = (root / "ZNXPCShmemEnvelope.h").read_text()
envelope = (root / "ZNXPCShmemEnvelope.m").read_text()
protocol = (root / "ZNXPCShmemProbeProtocol.h").read_text()
service = (root / "ZNXPCShmemProbeService.m").read_text()
client = (root / "ZNXPCShmemProbeClient.m").read_text()
readme = (root / "README.md").read_text()

for marker in ("NSSecureCoding", "xpc_object_t sharedMemoryObject"):
    assert marker in header, marker
for marker in ("isKindOfClass:[NSXPCCoder class]", "XPC_TYPE_SHMEM",
               "xpc_retain(sharedMemoryObject)", "decodeObjectOfClass:[NSUUID class]",
               "byteLength > ZNXPCShmemMaximumBytes",
               "decodeXPCObjectOfType:XPC_TYPE_SHMEM"):
    assert marker in envelope, marker
assert "setClasses:[NSSet setWithObject:[ZNXPCShmemEnvelope class]]" in service
assert "xpc_shmem_map" in service
assert "memcmp(bytes, ZNXPCShmemProbeInput" in service
assert "munmap(mappedRegion, mappedLength)" in service
assert "receiverUnmapped" in protocol and "receiverUnmapped" in service
for marker in ("mmap(NULL", "MAP_SHARED", "xpc_shmem_create", "NSXPCConnection",
               "ZNXPCShmemProbeInterface()", "dispatch_semaphore_wait",
               "receiverUnmapped", "senderSawReceiverWrite", "unlink(filePath.fileSystemRepresentation)"):
    assert marker in client, marker
assert "quarantined" in client
assert "same-process unit test is not an acceptable substitute" in readme
assert "not yet wired to a real second process" in readme
print("PASS: XPC shmem probe source invariants; runtime/build remain NOT VERIFIED.")
