#pragma once
/* LogicBridge: no CrashReporter; crash messages go to stderr via objc4's own path. */
#define CRSetCrashLogMessage(m) ((void)(m))
#define CRSetCrashLogMessage2(m) ((void)(m))
#define CRGetCrashLogMessage() ((const char *)0)
#define CRASHREPORTER_ANNOTATIONS_SECTION "__crash_info"
