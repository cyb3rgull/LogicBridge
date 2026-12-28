/*
 * This file is part of the Darling Windows port.
 *
 * Copyright (C) 2026 Darling Windows port contributors
 *
 * Licensed under the GNU General Public License, version 3.
 */

#pragma once

#include <filesystem>
#include <string>
#include <vector>

#include "darling_windows_macho.h"

namespace darling::windows_host {

struct DarwinLaunchOptions final {
	std::filesystem::path prefix;
	std::vector<std::filesystem::path> rpaths;
	std::vector<std::string> arguments;
	std::vector<std::string> environment;
	std::vector<DyldResolvedBinding> host_bindings;
	// Darwin launch state carries argv/envp and a separate Apple-parameter
	// vector. DarwinStart lays out all three on the guest stack; compatible-main
	// entry calls consume argc/argv/envp directly.
	std::vector<std::string> apple_parameters;
	DarwinEntryAbi entry_abi = DarwinEntryAbi::CompatibleMain;
	// Zero keeps host-preferred slice selection; explicit values select a
	// guest architecture in fat binaries and for every dependency image.
	std::int32_t preferred_cpu_type = 0;
    bool preflight = false;
	// Continue past required dependency images that are absent on this host and
	// bind their imports to named trap entries instead of failing the launch.
	// The gaps stay visible on stderr as DEFERRED_IMAGE/DEFERRED_IMPORT lines.
	bool tolerate_missing = false;
};

class DarwinBootstrap final {
public:
	[[nodiscard]] static int Run(
		const std::filesystem::path& image_path,
		const DarwinLaunchOptions& options);
};

} // namespace darling::windows_host
