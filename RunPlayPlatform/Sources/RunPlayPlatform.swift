// Temporary shim: RunPlayPlatform's code now lives in RunPlayCore. This module
// only re-exports RunPlayCore so Studio and RunPlayPlatformTests build
// unchanged while the stack moves them over. Deleted by PR 3d of this stack.
@_exported import RunPlayCore
