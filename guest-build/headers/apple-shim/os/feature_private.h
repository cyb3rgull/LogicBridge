#pragma once
/* LogicBridge: no OS feature flags; every flag reads as disabled. */
#define os_feature_enabled(domain, feature) 0
#define os_feature_enabled_simple(domain, feature, def) (def)
