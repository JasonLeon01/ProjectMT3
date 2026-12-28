#!/usr/bin/env python3
"""CI-only cleanup, package inspection and provenance for every platform."""
import argparse
import datetime
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import struct
import subprocess
import tarfile
import tempfile
from urllib.parse import urlsplit
import xml.etree.ElementTree as ET
import zipfile
import zlib

GROUPS = ("Assets", "Data", "Scripts")
MCP_TEMPLATES = ("CodexConfig.toml.template", "ClaudeMcp.json.template")
MCP_LOCAL_FILES = (".codex/config.toml", ".mcp.json")
HEADER = struct.Struct("<4sHHIIQQII")
ENTRY = struct.Struct("<IIQQQII")
BLOCK = struct.Struct("<III")
BLOCK_SIZE = 1024 * 1024


def require(condition, message):
    if not condition:
        raise ValueError(message)


def server_url():
    url = os.environ.get("LUDORK_SERVER_URL", "")
    require(bool(url), "Missing required environment variable: LUDORK_SERVER_URL")
    # Keep the existing host[:port] shorthand for every client target.
    if not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", url):
        url = "http://" + url
    try:
        endpoint = urlsplit(url)
        valid = (endpoint.scheme in ("http", "https") and endpoint.hostname and endpoint.username is None
                 and endpoint.port != 0 and not endpoint.netloc.endswith(":") and endpoint.path in ("", "/")
                 and not any(c in url for c in "?#\\") and not any(ord(c) <= 32 or ord(c) == 127 for c in url))
    except ValueError:
        valid = False
    require(valid, "LUDORK_SERVER_URL must be http(s)://host[:port] without a project or API path")
    host = endpoint.hostname.rstrip(".").lower()
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        require(host != "localhost" and not host.endswith(".localhost"), "Local server URL in Release build")
    else:
        address = getattr(address, "ipv4_mapped", None) or address
        require(not address.is_loopback and not address.is_unspecified, "Local server URL in Release build")
    return url.rstrip("/")


def package_server(project, output):
    server_url()
    project_id = "ProjectMT3"
    version = json.loads((project / "Main.proj").read_text(encoding="utf-8-sig"))["packaging"]["version"]
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version), "Invalid project version")
    settings = {"project": project_id}
    for field, name in (("gamePort", "LUDORK_SERVER_PORT"), ("managementPort", "LUDORK_SERVER_MANAGEMENT_PORT")):
        value = os.environ.get(name, "")
        require(re.fullmatch(r"[0-9]{1,5}", value) and 1 <= int(value) <= 65535,
                f"{name} must be a port number between 1 and 65535")
        settings[field] = int(value)
    require(settings["gamePort"] != settings["managementPort"], "Server ports must differ")
    for field, secret in (("key", "LUDORK_SERVER_KEY"), ("password", "LUDORK_SERVER_ADMIN_PASSWORD")):
        require(bool(os.environ.get(secret)), f"Missing required environment variable: {secret}")
        settings[field] = os.environ[secret]

    # The same entry point as the editor builds the backend, web UI and private Lua project.
    env = {k: v for k, v in os.environ.items() if not k.startswith("LUDORK_SERVER_")}
    with tempfile.TemporaryDirectory() as temp:
        staging = Path(temp).resolve() / "LudorkServer"
        subprocess.run(["node", "tools/project.mjs", "pack", staging], cwd=project / "Server",
                       env=env, input=json.dumps(settings), text=True, check=True)
        config_path = staging / "config/project.json"
        entry = json.loads(config_path.read_text(encoding="utf-8"))
        require(entry["version"] == 1 and all(entry[k] == settings[k] for k in ("project", "gamePort", "managementPort")),
                "Invalid server project or port configuration")
        require(entry["keyHash"] == hashlib.sha256(settings["key"].encode()).hexdigest()
                and re.fullmatch("[0-9a-f]{32}", entry["passwordSalt"])
                and re.fullmatch("[0-9a-f]{128}", entry["passwordHash"])
                and not {"key", "password"}.intersection(entry), "Invalid deployment credentials")

        private = "projects/" + project_id.encode().hex() + "/"
        required = {"config/project.json", "package.json", "package-lock.json", "frontend/index.html",
                    "backend/main.js", "backend/management.js", "backend/lua-worker.js",
                    "start.sh", "start.bat", "tools/start.mjs", "deploy.sh", "deploy.bat", "tools/deploy.mjs",
                    "lua/Framework/Net.lua", "lua/Common/Enums/NetRpc.lua", "lua/Common/MessagePhrases.lua",
                    private + "Main.lua", private + "Guest.lua", private + "MapMessages.lua"}
        files = {}
        for path in staging.rglob("*"):
            relative = path.relative_to(staging)
            require(not path.is_symlink() and not {"node_modules", ".git", ".env"}.intersection(relative.parts),
                    "Unsafe server package entry")
            if path.is_dir():
                continue
            key = relative.as_posix()
            allowed = (key in required or key in ("README.md", ".emmyrc.json")
                       or key.startswith("backend/") and path.suffix == ".js"
                       or key.startswith("frontend/assets/") and path.suffix in
                       (".js", ".css", ".svg", ".png", ".jpg", ".jpeg", ".webp", ".ico", ".woff", ".woff2")
                       or key.startswith("third-party/") and path.suffix in (".md", ".txt")
                       or key.startswith(("lua/", private)) and path.suffix == ".lua")
            require(allowed and path.is_file(), f"Unexpected server package entry: {key}")
            files[key] = path
        require(required <= files.keys(), "Missing server deployment files")
        output.mkdir(parents=True, exist_ok=True)
        archive = output / f"ProjectMT3-Server-{version}.tar.gz"
        with tarfile.open(archive, "w:gz") as tar:
            for key, path in sorted(files.items()):
                info = tar.gettarinfo(str(path), "LudorkServer/" + key)
                info.mode = 0o600 if path == config_path else 0o755 if key.endswith(".sh") else 0o644
                with path.open("rb") as data:
                    tar.addfile(info, data)
        print(f"Packaged {archive.name} ({len(files)} files)")


def clean(project, output):
    require(os.environ.get("GITHUB_ACTIONS") == "true", "Cleanup is only allowed on CI")
    project = project.resolve()
    require(not output.is_symlink(), "Refusing to clean an output symlink")
    output = output.resolve()
    require(project == Path(os.environ["GITHUB_WORKSPACE"]).resolve(), "Unexpected checkout")
    temporary = Path(os.environ["RUNNER_TEMP"]).resolve()
    require(output.is_relative_to(temporary) and output != temporary, "Output must be inside RUNNER_TEMP")
    for target in [*(project / name for name in ("build", "build-web", "bin", "Intermediate", "Cache", "EditorCache")), output]:
        require(not target.is_symlink(), f"Refusing to clean a symlink: {target}")
        if target.exists():
            shutil.rmtree(target)
    output.mkdir(parents=True)


def is_signing_material(name):
    path = Path(name)
    return path.suffix.lower() in {
        ".p12", ".pfx", ".pkcs12", ".jks", ".keystore", ".pem", ".key", ".cer",
        ".p7b", ".p8", ".mobileprovision",
    } or path.name.lower() == "harmony-signing.json"


def inspect_ldpak(path, group, reject_signing=False):
    # Read Ludork's block-compressed LDPK format; never unpack entries into the checkout.
    size = path.stat().st_size
    files = set()
    with path.open("rb") as stream:
        raw = stream.read(HEADER.size)
        require(len(raw) == HEADER.size, f"Truncated archive: {path}")
        magic, version, flags, group_size, count, index_offset, index_size, crc, reserved = HEADER.unpack(raw)
        require((magic, version, flags, reserved) == (b"LDPK", 1, 0, 0), f"Invalid LDPK header: {path}")
        require(group_size == len(group) and stream.read(group_size) == group.encode(), f"Wrong resource group: {path}")
        require(index_offset >= HEADER.size + group_size and index_offset % 8 == 0
                and index_offset + index_size == size, f"Invalid index bounds: {path}")
        stream.seek(index_offset)
        index = stream.read(index_size)
        require(zlib.crc32(index) & 0xffffffff == crc, f"Invalid index checksum: {path}")
        position = 0
        names = set()
        for _ in range(count):
            require(position + ENTRY.size <= len(index), f"Truncated index: {path}")
            length, entry_flags, offset, length_data, stored_size, data_crc, block_count = ENTRY.unpack_from(index, position)
            position += ENTRY.size
            require(length > 0 and position + length <= len(index), f"Invalid entry name: {path}")
            name = index[position:position + length].decode("utf-8")
            position += length
            require(name not in names and not name.startswith("/") and "\\" not in name
                    and all(part not in ("", ".", "..") for part in name.split("/")), f"Invalid entry path: {name}")
            names.add(name)
            if reject_signing:
                require(not is_signing_material(name), f"Signing material remains in {group}: {name}")
            require(entry_flags in (0, 1), f"Invalid entry flags: {name}")
            if entry_flags == 1:
                require((offset, length_data, stored_size, data_crc, block_count) == (0, 0, 0, 0, 0),
                        f"Invalid directory: {name}")
                continue
            require(offset % 8 == 0 and offset >= HEADER.size + group_size
                    and offset + stored_size <= index_offset, f"Invalid data bounds: {name}")
            require(block_count == (length_data + BLOCK_SIZE - 1) // BLOCK_SIZE
                    and position + block_count * BLOCK.size <= len(index), f"Invalid block count: {name}")
            stream.seek(offset)
            consumed, actual_crc, signature = 0, 0, b""
            for block_index in range(block_count):
                block_size, block_flags, block_crc = BLOCK.unpack_from(index, position)
                position += BLOCK.size
                raw_size = min(BLOCK_SIZE, length_data - block_index * BLOCK_SIZE)
                require(block_flags in (0, 1) and 0 < block_size <= stored_size - consumed
                        and (block_size == raw_size if block_flags == 0 else block_size < raw_size),
                        f"Invalid block bounds: {name}")
                chunk = stream.read(block_size)
                require(len(chunk) == block_size, f"Truncated block: {name}")
                consumed += block_size
                if block_flags == 1:
                    inflater = zlib.decompressobj()
                    chunk = inflater.decompress(chunk, raw_size + 1)
                    require(len(chunk) == raw_size and inflater.eof
                            and not inflater.unused_data and not inflater.unconsumed_tail,
                            f"Invalid compressed block: {name}")
                require(zlib.crc32(chunk) & 0xffffffff == block_crc, f"Invalid block checksum: {name}")
                if not signature:
                    signature = chunk[:4]
                actual_crc = zlib.crc32(chunk, actual_crc)
            require(consumed == stored_size, f"Invalid stored size: {name}")
            require(actual_crc & 0xffffffff == data_crc, f"Invalid data checksum: {name}")
            lower = name.lower()
            require(not lower.endswith(".lua"), f"Lua source remains in {group}: {name}")
            if group == "Data":
                require(not lower.endswith(".json"), f"Unencrypted data remains: {name}")
                if lower.endswith(".ldc"):
                    require(signature == b"LDDC", f"Invalid encrypted data: {name}")
            if group == "Scripts" and lower.endswith(".luac"):
                require(signature == b"\x1bLua", f"Invalid compiled Lua: {name}")
            files.add(name)
        require(position == len(index), f"Trailing index bytes: {path}")
    if group == "Scripts":
        require("Entry.luac" in files, "Compiled Lua entry is missing")
    if group == "Data":
        require("BuildInfo.ldc" in files and "Configs/System.ldc" in files, "Encrypted game data is missing")
    return len(files)


def validate(root):
    require(not (root / "Server").exists(), "Server directory in client package")
    for group in GROUPS:
        require(not (root / group).exists(), f"Loose resource group remains: {group}")
        path = root / f"{group}.ldpak"
        require(path.is_file() and not path.is_symlink(), f"Resource archive missing: {path}")
        print(f"Validated {group}: {inspect_ldpak(path, group)} files")


def validate_webgl(root, site):
    # A case-insensitive macOS volume also resolves Main.js to h5mota's main.js.
    names = set(os.listdir(site))
    require("main.js" in names, "Missing lowercase h5mota entry main.js")
    require(names.isdisjoint({"Main.js", "Main.data", "Main.wasm"}), "Unhashed WebGL runtime file")
    index = (site / "index.html").read_text(encoding="utf-8")
    require("LUDORK_WEB_ASSETS" not in index and "LUDORK_WEB_H5MOTA" not in index,
            "Unresolved WebGL host placeholder")
    config = re.search(r'\bludorkH5Mota:\s*(\{[^\n]*\})\s*,', index)
    require(config and json.loads(config[1]).get("name") == "ProjectMT3", "Invalid h5mota game name")
    require(not (root / "Server").exists(), "Server directory in WebGL package")
    for group in GROUPS:
        require(not (root / f"{group}.ldpak").exists(), f"Packed WebGL resource archive remains: {group}.ldpak")
        group_dir = root / group
        require(group_dir.is_dir() and not group_dir.is_symlink(), f"WebGL resource directory missing: {group_dir}")
        files = set()
        for entry in group_dir.rglob("*"):
            require(not entry.is_symlink(), f"Symlink remains in WebGL {group}: {entry}")
            if not entry.is_file():
                continue
            relative = entry.relative_to(group_dir).as_posix()
            lower = relative.lower()
            require(not lower.endswith(".lua"), f"Lua source remains in WebGL {group}: {relative}")
            if group == "Data":
                require(not lower.endswith(".ldc"), f"Encrypted data remains in WebGL {group}: {relative}")
            if group == "Scripts" and lower.endswith(".luac"):
                with entry.open("rb") as stream:
                    require(stream.read(4) == b"\x1bLua", f"Invalid compiled Lua in WebGL: {relative}")
            files.add(relative)
        if group == "Assets":
            for name in ("System/VirtualJoystickBase.png", "System/VirtualJoystickThumb.png"):
                require(name in files, f"WebGL virtual joystick asset is missing: Assets/{name}")
        if group == "Scripts":
            for name in ("Entry", "Global/H5Mota", "Source/GameClear", "Source/Configs/H5MotaBoards",
                         "Source/Windows/WindowH5MotaName", "Internal/UI/WindowH5MotaName"):
                require(f"{name}.luac" in files, f"Compiled WebGL script is missing: {name}")
        if group == "Data":
            for name in ("BuildInfo.json", "Configs/System.json", "RuntimeSettings.json", "UI/WindowH5MotaName.json"):
                require(name in files, f"Plain WebGL data is missing: Data/{name}")
            settings = json.loads((group_dir / "RuntimeSettings.json").read_text(encoding="utf-8"))
            require(settings.get("encryptShaders") is False and settings.get("encryptData") is False,
                    "WebGL RuntimeSettings.json must disable shader and data encryption")
        print(f"Validated WebGL {group}: {len(files)} files")
    inputs_path = root / "WebAnimationInputs.json"
    require(inputs_path.is_file() and not inputs_path.is_symlink(),
            f"WebGL animation input manifest missing: {inputs_path}")
    inputs = json.loads(inputs_path.read_text(encoding="utf-8"))
    require(
        isinstance(inputs, dict)
        and all(
            isinstance(k, str) and k.startswith("/Game/")
            and isinstance(v, str) and re.fullmatch(r"[0-9a-f]{64}", v) is not None
            for k, v in inputs.items()
        ),
        "WebGL WebAnimationInputs.json must map /Game/ paths to SHA-256 hex digests",
    )
    print(f"Validated WebGL WebAnimationInputs.json: {len(inputs)} entries")


def validate_apk(apk):
    with zipfile.ZipFile(apk) as archive, tempfile.TemporaryDirectory(dir=os.environ.get("RUNNER_TEMP")) as temporary:
        names = archive.namelist()
        require(not any("Server" in Path(name).parts for name in names), "Server directory in APK")
        for group in GROUPS:
            name = f"assets/{group}.ldpak"
            require(names.count(name) == 1 and not any(n.startswith(f"assets/{group}/") for n in names),
                    f"Invalid APK resource layout: {group}")
            require(archive.getinfo(name).compress_type == zipfile.ZIP_STORED, f"APK recompressed {name}")
            target = Path(temporary) / f"{group}.ldpak"
            with archive.open(name) as source, target.open("wb") as destination:
                shutil.copyfileobj(source, destination)
        validate(Path(temporary))


def inspect_zip(archive, label):
    names = archive.namelist()
    require(len(names) == len(set(names)), f"Duplicate {label} entries")
    for info in archive.infolist():
        name = info.filename
        require(name and not name.startswith("/") and "\\" not in name
                and all(part not in ("", ".", "..") for part in name.rstrip("/").split("/")),
                f"Invalid {label} path: {name}")
        require(not stat.S_ISLNK(info.external_attr >> 16), f"Symlink in {label}: {name}")
        require(not is_signing_material(name), f"Signing material in {label}: {name}")
        require("Server" not in Path(name).parts, f"Server directory in {label}")
    require(archive.testzip() is None, f"Corrupt {label} entry")
    return names


def validate_hap(hap, project):
    require(hap.is_file() and not hap.is_symlink(), "Signed HAP is missing or is a symlink")
    version = json.loads((project / "Main.proj").read_text(encoding="utf-8"))["packaging"]["version"]
    require(isinstance(version, str), "Invalid project package version")
    match = re.fullmatch(rf"ProjectMT3-{re.escape(version)}\.(20\d{{8}})-harmony-signed\.hap", hap.name)
    require(match is not None, "Expected one ProjectMT3 signed dev HAP")
    built_at = datetime.datetime.strptime(match[1], "%Y%m%d%H")
    with zipfile.ZipFile(hap) as archive, tempfile.TemporaryDirectory(dir=os.environ.get("RUNNER_TEMP")) as temporary:
        names = inspect_zip(archive, "HAP")
        require("module.json" in names, "HAP module.json is missing")
        manifest = json.loads(archive.read("module.json"))
        app, module = manifest.get("app", {}), manifest.get("module", {})
        require(app.get("bundleName") == "com.ludork.projectmt3.76adf92ced"
                and app.get("versionName") == version and app.get("versionCode") == int(built_at.strftime("%y%m%d%H")),
                "HAP identity or version does not match ProjectMT3")
        require(app.get("buildMode") == "release" and app.get("debug") is False, "HAP must use the Release build")
        require(module.get("name") == "entry" and module.get("type") == "entry"
                and module.get("mainElement") == "EntryAbility"
                and sorted(module.get("deviceTypes", [])) == ["2in1", "phone", "tablet"], "Invalid HarmonyOS device types or entry module")
        native = "libs/arm64-v8a/libentry.so"
        require(native in names, "HAP native entry is missing")
        with archive.open(native) as stream:
            header = stream.read(20)
        require(len(header) == 20 and header[:6] == b"\x7fELF\x02\x01"
                and int.from_bytes(header[18:20], "little") == 183, "HAP native entry is not arm64 ELF")
        runtime_name = "resources/rawfile/ludork-runtime.zip"
        hash_name = "resources/rawfile/ludork-runtime.sha256"
        require(runtime_name in names and hash_name in names, "HAP runtime archive or checksum is missing")
        require(archive.getinfo(runtime_name).compress_type == zipfile.ZIP_STORED, "HAP recompressed its runtime archive")
        digest = archive.read(hash_name).decode("ascii").strip()
        require(re.fullmatch(r"[0-9a-f]{64}", digest) is not None, "Invalid HAP runtime checksum")
        root = Path(temporary)
        runtime_path = root / "runtime.zip"
        with archive.open(runtime_name) as source, runtime_path.open("wb") as destination:
            shutil.copyfileobj(source, destination)
        with runtime_path.open("rb") as stream:
            require(hashlib.file_digest(stream, "sha256").hexdigest() == digest, "HAP runtime checksum mismatch")
        with zipfile.ZipFile(runtime_path) as runtime:
            runtime_names = inspect_zip(runtime, "HAP runtime")
            for group in GROUPS:
                name = f"{group}.ldpak"
                require(name in runtime_names and not any(n.rstrip("/") == group or n.startswith(f"{group}/") for n in runtime_names),
                        f"Invalid HAP runtime resource layout: {group}")
                require(runtime.getinfo(name).compress_type == zipfile.ZIP_STORED, f"HAP runtime recompressed {name}")
                target = root / name
                with runtime.open(name) as source, target.open("wb") as destination:
                    shutil.copyfileobj(source, destination)
                print(f"Validated {group}: {inspect_ldpak(target, group, reject_signing=True)} files")
    print("Validated HAP identity, runtime checksum and packed encrypted resources")


def install_standalone_mcp(templates, output):
    config = json.loads((output / "Main.proj").read_bytes())
    require(config.get("Cpp") is False, "MCP templates must be installed into the Standalone output")
    prompts = sorted((templates / "AgentPrompts").glob("*.md"))
    files = {Path("AGENTS.md"): templates / "AGENTS.md.template"}
    files.update({Path("AgentPrompts") / p.name: p for p in prompts})
    files.update({Path("MCP") / name: templates / name for name in MCP_TEMPLATES})
    helpers = Path(__file__).resolve().parents[1] / "standalone-mcp"
    files.update({Path("MCP") / name: helpers / name for name in ("Setup.ps1", "README.md")})
    for name in ("AGENTS.md", "CLAUDE.md", "AgentPrompts", "MCP", *MCP_LOCAL_FILES):
        require(not os.path.lexists(output / name), f"Conflicting Standalone file: {name}")
    for source in files.values():
        require(source.is_file() and not source.is_symlink() and source.stat().st_size,
                f"Missing or invalid Standalone MCP input: {source}")
    for relative, source in files.items():
        target = output / relative
        target.parent.mkdir(exist_ok=True)
        shutil.copyfile(source, target)

    # Use Claude's relative import because the Windows artifact is distributed as a ZIP.
    (output / "CLAUDE.md").write_text("@AGENTS.md\n", encoding="utf-8", newline="\n")
    with (output / ".gitignore").open("a", encoding="utf-8", newline="\n") as ignore:
        ignore.write("\n" + "".join(f"/{name}\n" for name in MCP_LOCAL_FILES))
    print(f"Installed Ludork MCP guide, {len(prompts)} task prompts and portable client templates")


def validate_standalone_mcp(output):
    import tomllib

    guide = (output / "AGENTS.md").read_text(encoding="utf-8")
    prompts = {p.name for p in (output / "AgentPrompts").glob("*.md") if p.is_file() and p.stat().st_size}
    linked = set(re.findall(r"\]\(AgentPrompts/([^)]+\.md)\)", guide))
    require(len(prompts) >= 9 and prompts == linked, "Missing or unlisted Ludork task prompts")
    require((output / "CLAUDE.md").read_text(encoding="utf-8").strip() == "@AGENTS.md",
            "CLAUDE.md must reference the packaged AGENTS.md")
    ignore = (output / ".gitignore").read_text(encoding="utf-8").splitlines()
    for name in MCP_LOCAL_FILES:
        require(not os.path.lexists(output / name) and f"/{name}" in ignore,
                f"Machine-specific MCP settings must stay local: {name}")
    mcp = output / "MCP"
    expected = {"command": "@LUDORK_EDITOR@", "args": ["--mcp", "--project", "@LUDORK_PROJECT@"]}
    codex = tomllib.loads((mcp / "CodexConfig.toml.template").read_text(encoding="utf-8"))
    claude = json.loads((mcp / "ClaudeMcp.json.template").read_bytes())
    require(codex == {"mcp_servers": {"ludork": expected}}
            and claude == {"mcpServers": {"ludork": {"type": "stdio", **expected}}},
            "Expected portable, read-only Ludork MCP templates")
    require((mcp / "Setup.ps1").is_file() and (mcp / "README.md").is_file(), "Missing MCP setup files")


def validate_standalone(project, output):
    config = json.loads((project / "Main.proj").read_text(encoding="utf-8-sig"))
    config["Cpp"] = False
    config["IncludeServer"] = False
    config["RunLocalServer"] = False
    config.pop("compiler", None)
    config.setdefault("packaging", {})["dev"] = False
    actual = json.loads((output / "Main.proj").read_text(encoding="utf-8"))
    require(actual == config,
            "Standalone Main.proj changed settings beyond Cpp, IncludeServer, RunLocalServer, compiler and packaging.dev")
    require((output / ".emmyrc.json").read_bytes() == (project / ".emmyrc.json").read_bytes(),
            "Standalone EmmyLua configuration does not match the source")

    for group in GROUPS:
        require((output / group).is_dir(), f"Standalone resource directory missing: {group}")
        require(not (output / f"{group}.ldpak").exists(), f"Packed standalone resources: {group}")
    for name in ("Scripts/Entry.lua", "Data/Configs/System.json", "Main.exe", "Binaries/Main.exe"):
        require((output / name).is_file(), f"Standalone project is missing {name}")
    require((output / "Scripts/stub").is_dir(), "Standalone Lua stubs are missing")
    for name in ("Engine", "Application", "Server", "build", "bin", "Intermediate", "Cache", "Save", ".git"):
        require(not (output / name).exists(), f"Development/local directory in standalone project: {name}")
    require(not (output / "EditorCache/ProjectExport.json").exists(), "Source export state remains in Standalone project")
    validate_standalone_mcp(output)
    print("Validated editable Standalone project and preserved project settings")


def validate_windows_project(project, standalone=False, compiler_path=None):
    config = json.loads((project / "Main.proj").read_text(encoding="utf-8-sig"))
    require(isinstance(config, dict), "Main.proj must contain an object")
    if standalone:
        require(compiler_path is not None and compiler_path.is_absolute()
                and compiler_path.name.lower() == "clang-cl.exe" and compiler_path.is_file(),
                "Windows Standalone CI requires an absolute clang-cl.exe path")
        selected = config.get("compiler")
        require(isinstance(selected, str) and Path(selected).is_absolute()
                and Path(selected).resolve() == compiler_path.resolve(),
                "Standalone Main.proj must select the requested clang-cl.exe")
    else:
        require(compiler_path is None and "compiler" not in config,
                "Windows game packaging requires MSVC: omit Main.proj compiler")


def windows_build_metadata(project, standalone=False):
    build = project / "build"
    cache = dict(re.findall(r"^([^/#\n][^:\n]*):[^=\n]+=(.*)$",
                            (build / "CMakeCache.txt").read_text(encoding="utf-8"), re.MULTILINE))
    generator = "Ninja" if standalone else "Visual Studio 17 2022"
    compiler_id = "Clang" if standalone else "MSVC"
    require(cache.get("CMAKE_GENERATOR") == generator, f"Windows CI requires the {generator} generator")
    require(cache.get("CMAKE_BUILD_TYPE") == "Release", "Windows CI requires a Release build")
    if not standalone:
        require(cache.get("CMAKE_GENERATOR_PLATFORM") == "x64", "Windows game packaging requires x64")
    cmake_version = ".".join(cache[f"CMAKE_CACHE_{part}_VERSION"] for part in ("MAJOR", "MINOR", "PATCH"))
    compiler_file = build / "CMakeFiles" / cmake_version / "CMakeCXXCompiler.cmake"
    compiler = {name: value.strip('"') for name, value in re.findall(
        r'^set\((CMAKE_CXX_\w+) ([^\n]*)\)$', compiler_file.read_text(encoding="utf-8"), re.MULTILINE)}
    require(compiler.get("CMAKE_CXX_COMPILER_ID") == compiler_id
            and compiler.get("CMAKE_CXX_COMPILER_ARCHITECTURE_ID") == "x64",
            f"Windows CI must produce native {compiler_id} x64 binaries")
    toolchain = {}
    if standalone:
        selected = Path(compiler.get("CMAKE_CXX_COMPILER", ""))
        validate_windows_project(project, standalone=True, compiler_path=selected)
        require(compiler.get("CMAKE_CXX_SIMULATE_ID") == "MSVC", "Standalone Clang must use the MSVC ABI")
        state = json.loads((project / "EditorCache/WindowsNativeToolchain.json").read_text(encoding="utf-8"))
        require(Path(state.get("compiler", "")).resolve() == selected.resolve(),
                "Standalone compiler metadata differs from the native build")
        for key, name in (("CMAKE_LINKER", "lld-link.exe"), ("CMAKE_AR", "llvm-lib.exe")):
            require(Path(cache.get(key, "")).resolve() == selected.with_name(name).resolve(),
                    f"Standalone Clang must use its matching {name}")
        require(Path(cache.get("CMAKE_MAKE_PROGRAM", "")).resolve() == Path(state.get("ninja", "")).resolve(),
                "Standalone Ninja metadata differs from the native build")
        sdk = state.get("windowsSdkVersion", "").rstrip("\\/")
        visual_studio = state.get("visualStudio")
        toolchain = {
            "ninja_path": state.get("ninja"),
            "ninja_version": state.get("ninjaVersion"),
            "linker_version": state.get("linkerVersion"),
        }
    else:
        validate_windows_project(project)
        main_project = ET.parse(build / "Main.vcxproj").getroot()
        sdk = main_project.findtext(".//{*}WindowsTargetPlatformVersion")
        visual_studio = cache.get("CMAKE_GENERATOR_INSTANCE")
    data = {
        "generator": cache["CMAKE_GENERATOR"],
        "architecture": compiler["CMAKE_CXX_COMPILER_ARCHITECTURE_ID"],
        "compiler_id": compiler["CMAKE_CXX_COMPILER_ID"],
        "compiler_version": compiler.get("CMAKE_CXX_COMPILER_VERSION"),
        "compiler_path": compiler.get("CMAKE_CXX_COMPILER"),
        "visual_studio_instance": visual_studio,
        "windows_sdk": sdk,
        "cmake_version": cmake_version,
        **toolchain,
    }
    require(all(data.values()), "Windows native toolchain metadata is incomplete")
    print("Windows native toolchain: " + json.dumps(data))
    return data


def validate_mobile_monitor(project, platform, artifact):
    with zipfile.ZipFile(artifact) as archive:
        if platform == "ios-arm64":
            info, = (name for name in archive.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name))
            executable = info.removesuffix("Info.plist") + plistlib.loads(archive.read(info))["CFBundleExecutable"]
        else:
            executable = "lib/arm64-v8a/libludork.so" if platform == "android-arm64-v8a" else "libs/arm64-v8a/libentry.so"
        runtime = archive.read(executable)
    project_id = json.loads((project / "Main.proj").read_bytes())["projectId"].lower().encode("ascii")
    enabled = not os.environ["GITHUB_REF"].startswith("refs/tags/v")
    if enabled:
        require(project_id in runtime, f"Missing ProjectMT3 performance monitor in {artifact.name}")
    else:
        require(project_id not in runtime and b"LUDORK-PERF/" not in runtime,
                f"Unexpected performance monitor in {artifact.name}")
    return enabled


def metadata(project, output, platform, artifact=None, signed=False, notarized=False, standalone=False):
    required = ("PROJECT_SHA", "LUDORK_SHA", "LUDORK_CHECKED_SHA", "LUDORK_RUN_ID", "LUDORK_ARTIFACT_ID")
    for name in required:
        require(bool(os.environ.get(name)), f"Missing metadata: {name}")
    data = {
        "project_commit": os.environ["PROJECT_SHA"],
        "engine_tree": subprocess.check_output(["git", "-C", str(project), "rev-parse", f"{os.environ['PROJECT_SHA']}:Engine"], text=True).strip(),
        "ludork_commit": os.environ["LUDORK_SHA"],
        "ludork_checked_commit": os.environ["LUDORK_CHECKED_SHA"],
        "ludork_run_id": os.environ["LUDORK_RUN_ID"],
        "ludork_artifact_id": os.environ["LUDORK_ARTIFACT_ID"],
        "ludork_run_url": f"https://github.com/JasonLeon01/Ludork/actions/runs/{os.environ['LUDORK_RUN_ID']}",
        "configuration": "Release", "channel": "dev", "platform": platform,
        "clean_build": True, "tools_cache_hit": False, "build_cache_hit": False,
        "encrypt_data": True, "compile_lua": True, "use_ldpak": True,
        "encrypt_shaders": False, "encrypt_saves": False,
        "virtual_joystick": platform in ("android-arm64-v8a", "ios-arm64", "harmony-arm64-v8a", "webgl"),
        "signed": signed, "notarized": notarized,
        "workflow_run_id": os.environ.get("GITHUB_RUN_ID"),
        "workflow_run_attempt": os.environ.get("GITHUB_RUN_ATTEMPT"),
    }
    if standalone:
        data.update(type="standalone", channel=None, encrypt_data=False, compile_lua=False, use_ldpak=False, virtual_joystick=False)
    elif platform == "webgl":
        data.update(encrypt_data=False, use_ldpak=False, h5mota_api=True)
    if platform == "windows-x64":
        data["native_toolchain"] = windows_build_metadata(project, standalone=standalone)
    if artifact:
        if platform in ("android-arm64-v8a", "harmony-arm64-v8a", "ios-arm64"):
            data["performance_monitor"] = validate_mobile_monitor(project, platform, artifact)
        with artifact.open("rb") as stream:
            data.update(artifact=artifact.name, artifact_sha256=hashlib.file_digest(stream, "sha256").hexdigest())
    (output / "build-info.json").write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("server-url")
    mcp = sub.add_parser("install-standalone-mcp")
    mcp.add_argument("templates", type=Path)
    mcp.add_argument("output", type=Path)
    windows_parser = sub.add_parser("validate-windows-project")
    windows_parser.add_argument("project", type=Path)
    windows_parser.add_argument("--standalone", action="store_true")
    windows_parser.add_argument("--compiler-path", type=Path)
    for command in ("clean", "metadata", "validate-standalone", "package-server"):
        item = sub.add_parser(command)
        item.add_argument("project", type=Path)
        item.add_argument("output", type=Path)
        if command == "metadata":
            item.add_argument("platform")
            item.add_argument("--artifact", type=Path)
            item.add_argument("--signed", action="store_true")
            item.add_argument("--notarized", action="store_true")
            item.add_argument("--standalone", action="store_true")
    for command in ("validate", "validate-apk"):
        sub.add_parser(command).add_argument("path", type=Path)
    webgl_parser = sub.add_parser("validate-webgl")
    webgl_parser.add_argument("path", type=Path)
    webgl_parser.add_argument("site", type=Path)
    hap_parser = sub.add_parser("validate-hap")
    hap_parser.add_argument("path", type=Path)
    hap_parser.add_argument("project", type=Path)
    args = parser.parse_args()
    if args.command == "server-url":
        print(server_url())
    elif args.command == "install-standalone-mcp":
        install_standalone_mcp(args.templates, args.output)
    elif args.command == "package-server":
        package_server(args.project, args.output)
    elif args.command == "validate-windows-project":
        validate_windows_project(args.project, args.standalone, args.compiler_path)
    elif args.command == "clean":
        clean(args.project, args.output)
    elif args.command == "validate-standalone":
        validate_standalone(args.project, args.output)
    elif args.command == "validate":
        validate(args.path)
    elif args.command == "validate-apk":
        validate_apk(args.path)
    elif args.command == "validate-webgl":
        validate_webgl(args.path, args.site)
    elif args.command == "validate-hap":
        validate_hap(args.path, args.project)
    else:
        metadata(args.project, args.output, args.platform, args.artifact, args.signed, args.notarized, args.standalone)


if __name__ == "__main__":
    main()
