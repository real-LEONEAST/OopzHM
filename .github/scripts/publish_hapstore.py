#!/usr/bin/env python3
"""Publish GitHub Release packages to HAP Store via its Open API."""

from __future__ import annotations

import argparse
import fnmatch
import http.client
import json
import os
from pathlib import Path
import re
import sys
from typing import Any, Dict, Mapping, Optional, Sequence, Tuple
import uuid


HOST = "www.sydxky.cn"
KEY_PAGE = f"https://{HOST}/api-open/"
ENDPOINT = "/api-open/upload_hap.php"
USER_AGENT = "HAP-Store-CLI/1.0"
CHUNK_SIZE = 1024 * 1024
MAX_FILE_SIZE = 2 * 1024**3
MAX_NOTES_LENGTH = 10000
REQUEST_TIMEOUT = 660
DEFAULT_ASSET_PATTERN = "*.hap"
SUPPORTED_EXTENSIONS = frozenset({".hap", ".app", ".hsp"})

KEY_PATTERN = re.compile(r"hso_[0-9a-f]{64}")
SECRET_LIKE_PATTERN = re.compile(r"hso_[0-9a-fA-F]{16,}")
BEARER_PATTERN = re.compile(r"(?i)(Bearer\s+)[^\s,;\"']+")

SUBMISSION_STATUS_LABELS: Dict[int, str] = {
    0: "待审核",
    1: "已上架",
}


class HapStoreError(Exception):
    """Raised when release preparation or HAP Store upload fails."""


def sanitize_message(text: str, secret: Optional[str] = None) -> str:
    """Redact API keys and Authorization Bearer values from log text."""
    sanitized = str(text)
    if secret:
        sanitized = sanitized.replace(secret, "[REDACTED]")
    sanitized = BEARER_PATTERN.sub(r"\1[REDACTED]", sanitized)
    sanitized = SECRET_LIKE_PATTERN.sub("[REDACTED]", sanitized)
    return sanitized


def read_api_key(env: Optional[Mapping[str, str]] = None) -> str:
    """Read and validate HAPSTORE_API_KEY without ever echoing its value."""
    source = os.environ if env is None else env
    key = source.get("HAPSTORE_API_KEY", "").strip()
    if not key:
        raise HapStoreError(f"缺少 HAPSTORE_API_KEY 环境变量，请先在 {KEY_PAGE} 生成密钥。")
    if not KEY_PATTERN.fullmatch(key):
        raise HapStoreError(f"HAPSTORE_API_KEY 格式无效，请使用 {KEY_PAGE} 提供的开放 API 密钥。")
    return key


def parse_app_id(raw_id: Any) -> int:
    """Validate and convert HAP Store application ID to a positive integer."""
    if isinstance(raw_id, bool):
        raise HapStoreError("HAPSTORE_APP_ID 无效，请配置为正整数投稿 ID。")
    text = str(raw_id).strip() if raw_id is not None else ""
    if not text or not re.fullmatch(r"[0-9]+", text):
        raise HapStoreError("HAPSTORE_APP_ID 无效，请配置为正整数投稿 ID。")
    app_id = int(text, 10)
    if app_id < 1:
        raise HapStoreError("HAPSTORE_APP_ID 必须大于 0。")
    return app_id


def _validate_safe_filename(name: str, label: str) -> str:
    if (
        not name
        or name in {".", ".."}
        or "/" in name
        or "\\" in name
        or "\r" in name
        or "\n" in name
        or Path(name).name != name
    ):
        raise HapStoreError(f"{label} 包含不安全字符。")
    return name


def select_release_asset(
    assets: Sequence[Mapping[str, Any]],
    pattern: str = DEFAULT_ASSET_PATTERN,
) -> Mapping[str, Any]:
    """Select exactly one supported package asset matching pattern."""
    effective_pattern = pattern.strip() or DEFAULT_ASSET_PATTERN
    available_names = [
        asset["name"]
        for asset in assets
        if isinstance(asset, Mapping) and isinstance(asset.get("name"), str)
    ]
    matches = [
        asset
        for asset in assets
        if isinstance(asset, Mapping)
        and isinstance(asset.get("name"), str)
        and fnmatch.fnmatchcase(asset["name"], effective_pattern)
    ]
    if not matches:
        available_desc = ", ".join(available_names) if available_names else "无"
        raise HapStoreError(
            f"按匹配模式 {effective_pattern!r} 未找到任何 Release 附件（可用附件：{available_desc}）。"
        )
    if len(matches) > 1:
        matched_names = ", ".join(str(asset["name"]) for asset in matches)
        raise HapStoreError(
            f"按匹配模式 {effective_pattern!r} 匹配到 {len(matches)} 个附件（{matched_names}），"
            "请仅保留单个匹配包或配置 HAPSTORE_ASSET_PATTERN。"
        )
    selected = matches[0]
    asset_name = _validate_safe_filename(selected["name"], "Release 附件名")
    extension = Path(asset_name).suffix.lower()
    if extension not in SUPPORTED_EXTENSIONS:
        raise HapStoreError(
            f"不支持的附件扩展名 {extension or '(无)'}（{asset_name}），仅支持 .hap、.app、.hsp。"
        )
    return selected


_FENCE_PATTERN = re.compile(r"^\s*(`{3,}|~{3,})")
_HEADING_PATTERN = re.compile(r"^\s*(#{1,6})\s+(.+?)\s*#*\s*$")
_SKIP_SECTION_ZH_PATTERN = re.compile(
    r"^(?:下载(?:安装)?|安装)(?:与(?:使用|安装|签名|校验|说明)|说明|方式|指南|步骤)?$"
)
_SKIP_SECTION_EN_PATTERN = re.compile(
    r"^(?:downloads?|install(?:ation)?|how\s+to\s+install)(?:\s*(?:&|and|/)\s*(?:use|usage|install(?:ation)?))?$",
    re.IGNORECASE,
)
_CHANGELOG_PATTERNS = (
    re.compile(r"^(?:\[)?full\s+changelog(?:\]\([^)]*\))?(?:\s*[:：].*)?$", re.IGNORECASE),
    re.compile(
        r"^(?:\[)?查看(?:自\s*.+?\s*以来的)?(?:全部|完整)(?:变更|更新|日志|改动|提交)(?:\]\([^)]*\))?(?:\s*[:：].*)?$"
    ),
    re.compile(
        r"^(?:\[)?(?:全部|完整)(?:变更|更新日志|更新说明|改动)(?:\]\([^)]*\))?\s*[:：]\s*(?:<?(?:https?://|www\.)|\[[^\]]+\]\(\s*<?(?:https?://|www\.))",
        re.IGNORECASE,
    ),
    re.compile(
        r"^\[[^\]]+\]\(\s*<?https?://[^\s)>]+/compare/[^\s)>]+>?\s*\)$",
        re.IGNORECASE,
    ),
)
_REF_LINK_DEF_PATTERN = re.compile(
    r"^\s*\[[^\]]+\]:\s*<?(?:https?://|www\.|mailto:|tg://)[^\s>]+>?(?:\s+.*)?$",
    re.IGNORECASE,
)
_MD_IMAGE_URL_PATTERN = re.compile(
    r"!\[[^\]]*\]\(\s*<?(?:https?://|www\.)(?:\([^)\s]*\)|[^)\s])+>?(?:\s+(?:\"[^\"]*\"|'[^']*'))?\s*\)",
    re.IGNORECASE,
)
_MD_LINK_URL_PATTERN = re.compile(
    r"\[([^\]]*)\]\(\s*<?(?:https?://|www\.|mailto:|tg://)(?:\([^)\s]*\)|[^)\s])+>?(?:\s+(?:\"[^\"]*\"|'[^']*'))?\s*\)",
    re.IGNORECASE,
)
_ANGLE_URL_PATTERN = re.compile(r"<(?:https?://|www\.|mailto:|tg://)[^>\s]+>", re.IGNORECASE)
_BACKTICK_URL_PATTERN = re.compile(r"`(?:https?://|www\.|mailto:|tg://)[^`\s]+`", re.IGNORECASE)
_PAREN_URL_PATTERN = re.compile(
    r"(?:\(\s*(?:https?://|www\.)[^\s)]+\s*\)|（\s*(?:https?://|www\.)[^\s）]+\s*）)",
    re.IGNORECASE,
)
_BARE_HTTP_URL_PATTERN = re.compile(
    r"https?://[^\s<>()\[\]\"'`，。；：！？、）】【》」』]+",
    re.IGNORECASE,
)
_BARE_WWW_URL_PATTERN = re.compile(
    r"(?<![\w/])www\.[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+(?:[^\s<>()\[\]\"'`，。；：！？、）】【》」』]*)",
    re.IGNORECASE,
)
_EMPTY_LIST_ITEM_PATTERN = re.compile(r"^\s*(?:>+\s*)?(?:[-*+•]|\d+[.)])?\s*[:：]?\s*$")
_MULTI_SPACE_PATTERN = re.compile(r"[ \t]{2,}")
_SENTENCE_END_CHARS = frozenset("。！？.!?;；")


def _is_skipped_section_heading(title: str) -> bool:
    cleaned = title.replace("*", "").replace("_", "").replace("`", "")
    cleaned = re.sub(r"^[^\w]+|[^\w]+$", "", cleaned)
    cleaned = _MULTI_SPACE_PATTERN.sub(" ", cleaned).strip()
    if not cleaned:
        return False
    return bool(
        _SKIP_SECTION_ZH_PATTERN.fullmatch(cleaned)
        or _SKIP_SECTION_EN_PATTERN.fullmatch(cleaned)
    )


def _is_changelog_line(line: str) -> bool:
    stripped = re.sub(r"^\s*(?:[-*+•]|\d+[.)])\s+", "", line).strip()
    if not stripped:
        return False
    normalized = stripped.replace("**", "").replace("__", "")
    if len(normalized) >= 2 and normalized[0] in {"*", "_"} and normalized[-1] == normalized[0]:
        normalized = normalized[1:-1].strip()
    return any(pattern.fullmatch(normalized) for pattern in _CHANGELOG_PATTERNS)


def _strip_line_urls(line: str) -> Optional[str]:
    if not line.strip():
        return ""
    updated = line
    updated = _MD_IMAGE_URL_PATTERN.sub("", updated)
    updated = _MD_LINK_URL_PATTERN.sub(r"\1", updated)
    updated = _ANGLE_URL_PATTERN.sub("", updated)
    updated = _BACKTICK_URL_PATTERN.sub("", updated)
    updated = _PAREN_URL_PATTERN.sub("", updated)
    updated = _BARE_HTTP_URL_PATTERN.sub("", updated)
    updated = _BARE_WWW_URL_PATTERN.sub("", updated)
    if updated != line:
        leading_len = len(updated) - len(updated.lstrip(" \t"))
        leading = updated[:leading_len]
        body = _MULTI_SPACE_PATTERN.sub(" ", updated[leading_len:]).rstrip()
        updated = f"{leading}{body}"
        if not updated.strip() or _EMPTY_LIST_ITEM_PATTERN.fullmatch(updated):
            return None
        return updated
    return updated.rstrip()


def _truncate_notes(text: str, max_length: int) -> str:
    if max_length <= 0:
        return ""
    if len(text) <= max_length:
        return text
    suffix = "..."
    if max_length <= len(suffix):
        return text[:max_length]
    budget = max_length - len(suffix)
    candidate = text[:budget]
    min_keep = budget // 2

    cut = -1
    newline_pos = candidate.rfind("\n")
    if newline_pos >= min_keep:
        cut = newline_pos
    if cut < 0:
        for idx in range(len(candidate) - 1, min_keep - 1, -1):
            if candidate[idx] in _SENTENCE_END_CHARS:
                cut = idx + 1
                break
    if cut < 0 and newline_pos > 0:
        cut = newline_pos
    if cut < 0:
        for idx in range(len(candidate) - 1, -1, -1):
            if candidate[idx] in _SENTENCE_END_CHARS:
                cut = idx + 1
                break
    if cut < 0:
        space_pos = max(candidate.rfind(" "), candidate.rfind("\t"))
        if space_pos >= min_keep:
            cut = space_pos

    if cut > 0:
        prefix = candidate[:cut].rstrip() or candidate.rstrip()
    else:
        prefix = candidate.rstrip()
    return f"{prefix}{suffix}"


def sanitize_notes(text: Optional[str], max_length: int = MAX_NOTES_LENGTH) -> str:
    """Remove download/install sections, changelog links, and external URLs from release notes."""
    if text is None:
        return ""
    normalized = text.replace("\r\n", "\n").replace("\r", "\n")
    kept = []
    skip_level: Optional[int] = None
    fence_char: Optional[str] = None
    fence_len = 0

    for line in normalized.split("\n"):
        fence_match = _FENCE_PATTERN.match(line)
        if fence_char is not None:
            if (
                fence_match
                and fence_match.group(1)[0] == fence_char
                and len(fence_match.group(1)) >= fence_len
                and not line[fence_match.end():].strip()
            ):
                fence_char = None
                fence_len = 0
            if skip_level is not None:
                continue
            if _REF_LINK_DEF_PATTERN.fullmatch(line) or _is_changelog_line(line):
                continue
            cleaned_line = _strip_line_urls(line)
            if cleaned_line is not None:
                kept.append(cleaned_line)
            continue

        if fence_match:
            fence_char = fence_match.group(1)[0]
            fence_len = len(fence_match.group(1))
            if skip_level is not None:
                continue
            cleaned_line = _strip_line_urls(line)
            if cleaned_line is not None:
                kept.append(cleaned_line)
            continue

        heading_match = _HEADING_PATTERN.match(line)
        if heading_match:
            level = len(heading_match.group(1))
            title = heading_match.group(2)
            if skip_level is not None and level <= skip_level:
                skip_level = None
            if skip_level is None and _is_skipped_section_heading(title):
                skip_level = level
                continue

        if skip_level is not None:
            continue
        if _REF_LINK_DEF_PATTERN.fullmatch(line) or _is_changelog_line(line):
            continue
        cleaned_line = _strip_line_urls(line)
        if cleaned_line is not None:
            kept.append(cleaned_line)

    collapsed = re.sub(r"\n{3,}", "\n\n", "\n".join(kept)).strip()
    return _truncate_notes(collapsed, max_length)


def format_notes_preview_markdown(notes: Optional[str]) -> str:
    """Format sanitized update_notes preview as Markdown for GITHUB_STEP_SUMMARY."""
    if not notes:
        return (
            "### HAP Store 清洗后更新说明\n\n"
            "清洗后为空，本次提交将省略 `update_notes` 字段。\n\n"
        )
    tilde_runs = [len(match.group(0)) for match in re.finditer(r"~{3,}", notes)]
    fence = "~" * max(4, (max(tilde_runs) + 1) if tilde_runs else 4)
    return (
        f"### HAP Store 清洗后更新说明（{len(notes)} 字符）\n\n"
        f"{fence}markdown\n"
        f"{notes}\n"
        f"{fence}\n\n"
    )


def emit_notes_preview(
    notes: Optional[str],
    secret: Optional[str] = None,
    env: Optional[Mapping[str, str]] = None,
) -> None:
    """Print sanitized notes preview to stdout and append to GITHUB_STEP_SUMMARY."""
    source = os.environ if env is None else env
    key = secret if secret is not None else (source.get("HAPSTORE_API_KEY", "").strip() or None)
    safe_notes = sanitize_message(notes, secret=key) if notes else ""
    if safe_notes:
        print(
            f"=== Sanitized HAP Store update_notes ({len(safe_notes)} chars) ===\n"
            f"{safe_notes}\n"
            "=== End sanitized HAP Store update_notes ==="
        )
    else:
        print("=== Sanitized HAP Store update_notes (empty; update_notes will be omitted) ===")

    markdown = sanitize_message(format_notes_preview_markdown(safe_notes), secret=key)
    write_step_summary(markdown, env=source)


def prepare_release_notes(
    body: Optional[str],
    release_url: str = "",
    max_length: int = MAX_NOTES_LENGTH,
) -> str:
    """Sanitize Release notes for HAP Store without appending any external URL."""
    del release_url
    return sanitize_notes(body, max_length=max_length)


def prepare_release_metadata(
    release_data: Mapping[str, Any],
    pattern: str = DEFAULT_ASSET_PATTERN,
    max_notes_length: int = MAX_NOTES_LENGTH,
) -> Tuple[str, str, str]:
    """Validate Release JSON and return (tag_name, asset_name, notes)."""
    if not isinstance(release_data, Mapping):
        raise HapStoreError("Release 元数据格式无效，预期为 JSON 对象。")
    if release_data.get("isDraft"):
        raise HapStoreError("该 Release 为草稿（draft），跳过同步到 HAP Store。")
    if release_data.get("isPrerelease"):
        raise HapStoreError("该 Release 为预发布版本（prerelease），跳过同步到 HAP Store。")

    raw_tag = release_data.get("tagName")
    tag = raw_tag.strip() if isinstance(raw_tag, str) else ""
    if not tag or "\r" in tag or "\n" in tag or tag.startswith("-"):
        raise HapStoreError("Release tagName 无效。")

    assets = release_data.get("assets")
    if not isinstance(assets, list):
        raise HapStoreError("Release 元数据缺少有效的 assets 列表。")
    selected = select_release_asset(assets, pattern)
    asset_name = str(selected["name"])

    raw_body = release_data.get("body")
    body = raw_body if isinstance(raw_body, str) else ""
    raw_url = release_data.get("url")
    release_url = raw_url if isinstance(raw_url, str) else ""
    notes = prepare_release_notes(body, release_url=release_url, max_length=max_notes_length)
    return tag, asset_name, notes


def prepare_release_dir(
    release_json_path: Path,
    work_dir: Path,
    pattern: str = "",
) -> int:
    """Validate release.json and write notes.md, tag.txt, and asset_name.txt."""
    try:
        release_data = json.loads(release_json_path.read_text(encoding="utf-8-sig"))
        tag, asset_name, notes = prepare_release_metadata(release_data, pattern=pattern)
        work_dir.mkdir(parents=True, exist_ok=True)
        with (work_dir / "notes.md").open("w", encoding="utf-8", newline="\n") as handle:
            handle.write(notes)
        emit_notes_preview(notes)
        with (work_dir / "tag.txt").open("w", encoding="utf-8", newline="\n") as handle:
            handle.write(tag)
        with (work_dir / "asset_name.txt").open("w", encoding="utf-8", newline="\n") as handle:
            handle.write(asset_name)
        return 0
    except (HapStoreError, OSError, json.JSONDecodeError, ValueError) as error:
        print(f"Release 元数据校验失败：{sanitize_message(str(error))}", file=sys.stderr)
        return 1


def validate_package(package: Path) -> Tuple[str, int]:
    """Validate package file existence, extension, and size bounds."""
    extension = package.suffix.lower()
    if extension not in SUPPORTED_EXTENSIONS or not package.is_file():
        raise HapStoreError("请选择有效的 .hap、.app 或 .hsp 安装包。")
    size = package.stat().st_size
    if not 0 < size <= MAX_FILE_SIZE:
        raise HapStoreError("安装包大小超出 2 GiB，或文件为空。")
    return extension, size


def read_update_notes(
    path: Optional[Path],
    max_length: int = MAX_NOTES_LENGTH,
) -> Optional[str]:
    """Read optional UTF-8 Markdown notes and sanitize; return None when empty."""
    if path is None:
        return None
    with path.open(encoding="utf-8-sig") as handle:
        content = handle.read(max_length + 1)
    if len(content) > max_length:
        raise HapStoreError(f"{path.name} 超过 {max_length} 字。")
    normalized = sanitize_notes(content, max_length=max_length)
    return normalized or None


def build_multipart_envelope(
    boundary: str,
    fields: Mapping[str, Any],
    extension: str,
) -> Tuple[bytes, bytes]:
    """Build multipart/form-data preamble and closing boundary."""
    preamble = bytearray()
    for name, value in fields.items():
        if value is not None:
            preamble.extend(
                f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n'.encode("utf-8")
            )
            preamble.extend(str(value).encode("utf-8"))
            preamble.extend(b"\r\n")
    preamble.extend(
        f'--{boundary}\r\nContent-Disposition: form-data; name="hap_file"; filename="package{extension}"\r\n'
        "Content-Type: application/octet-stream\r\n\r\n".encode("utf-8")
    )
    return bytes(preamble), f"\r\n--{boundary}--\r\n".encode("utf-8")


def extract_error_detail(data: Any, secret: Optional[str] = None) -> str:
    """Extract a sanitized error detail string from a HAP Store JSON payload."""
    if not isinstance(data, Mapping):
        return ""
    parts = []
    message = data.get("message")
    if isinstance(message, str) and message.strip():
        parts.append(message.strip())
    detail = data.get("detail")
    if isinstance(detail, str) and detail.strip() and detail.strip() not in parts:
        parts.append(detail.strip())
    errors = data.get("errors")
    if isinstance(errors, str) and errors.strip():
        parts.append(errors.strip())
    elif isinstance(errors, Mapping) and errors:
        parts.append(json.dumps(errors, ensure_ascii=False))
    elif isinstance(errors, list) and errors:
        parts.append(json.dumps(errors, ensure_ascii=False))
    return sanitize_message("；".join(parts), secret=secret)


def _auth_headers(key: str) -> Dict[str, str]:
    return {
        "Authorization": f"Bearer {key}",
        "User-Agent": USER_AGENT,
    }


def _raise_for_auth_status(status: int) -> None:
    if status in {401, 403}:
        raise HapStoreError(f"密钥无效、已停用或无权限（HTTP {status}）。请检查 {KEY_PAGE}。")


def verify_api_key(key: str, timeout: int = REQUEST_TIMEOUT) -> None:
    """Verify the HAP Store API key using HEAD, expecting HTTP 204."""
    connection = http.client.HTTPSConnection(HOST, timeout=timeout)
    try:
        connection.request("HEAD", ENDPOINT, headers=_auth_headers(key))
        response = connection.getresponse()
        response.read(CHUNK_SIZE)
        if response.status == 204:
            return
        _raise_for_auth_status(response.status)
        raise HapStoreError(f"密钥校验失败（HTTP {response.status}），请稍后重试。")
    finally:
        connection.close()


def upload_package_update(
    key: str,
    app_id: int,
    package: Path,
    update_notes: Optional[str] = None,
    timeout: int = REQUEST_TIMEOUT,
    boundary: Optional[str] = None,
) -> Dict[str, Any]:
    """Stream-upload a package update to HAP Store and return the parsed response."""
    validated_id = parse_app_id(app_id)
    extension, _ = validate_package(package)
    if update_notes is not None and len(update_notes) > MAX_NOTES_LENGTH:
        raise HapStoreError(f"更新说明超过 {MAX_NOTES_LENGTH} 字。")

    fields: Dict[str, Any] = {
        "operation": "update",
        "id": str(validated_id),
    }
    effective_notes = sanitize_notes(update_notes) if update_notes is not None else None
    if effective_notes:
        fields["update_notes"] = effective_notes

    multipart_boundary = boundary or uuid.uuid4().hex
    prefix, suffix = build_multipart_envelope(multipart_boundary, fields, extension)
    headers = _auth_headers(key)

    connection = http.client.HTTPSConnection(HOST, timeout=timeout)
    try:
        with package.open("rb") as stream:
            remaining = os.fstat(stream.fileno()).st_size
            if not 0 < remaining <= MAX_FILE_SIZE:
                raise HapStoreError("安装包大小超出 2 GiB，或文件为空。")
            headers["Content-Type"] = f"multipart/form-data; boundary={multipart_boundary}"
            headers["Content-Length"] = str(len(prefix) + remaining + len(suffix))
            connection.request("POST", ENDPOINT, headers=headers)
            connection.send(prefix)
            while remaining:
                chunk = stream.read(min(CHUNK_SIZE, remaining))
                if not chunk:
                    raise HapStoreError("上传时安装包被修改，请重新运行。")
                connection.send(chunk)
                remaining -= len(chunk)
            connection.send(suffix)

        response = connection.getresponse()
        raw_body = response.read(CHUNK_SIZE)
        _raise_for_auth_status(response.status)

        try:
            data = json.loads(raw_body)
        except (json.JSONDecodeError, UnicodeDecodeError):
            if response.status == 404:
                raise HapStoreError("无法更新该投稿（HTTP 404），请核对 HAPSTORE_APP_ID 和所属账号。") from None
            if response.status == 422:
                raise HapStoreError("投稿内容或安装包未通过校验（HTTP 422）。") from None
            raise HapStoreError(f"HAP Store 返回 HTTP {response.status}，请稍后重试。") from None

        if not isinstance(data, dict) or response.status != 200 or data.get("status") != "success":
            detail = extract_error_detail(data, secret=key)
            if response.status == 404:
                base = "无法更新该投稿（HTTP 404），请核对 HAPSTORE_APP_ID 和所属账号。"
                raise HapStoreError(f"{base} {detail}".strip())
            if response.status == 422:
                base = "投稿内容或安装包未通过校验（HTTP 422）。"
                raise HapStoreError(f"{base} {detail}".strip())
            raise HapStoreError(f"HTTP {response.status} {detail}".strip())
        return data
    finally:
        connection.close()


def format_submission_status(raw_status: Any) -> str:
    """Format HAP Store submission_status code (0=pending, 1=published)."""
    if raw_status is None or isinstance(raw_status, bool):
        return "未知"
    if isinstance(raw_status, int) and raw_status in SUBMISSION_STATUS_LABELS:
        return f"{SUBMISSION_STATUS_LABELS[raw_status]} ({raw_status})"
    text = str(raw_status).strip()
    if text in {"0", "1"}:
        code = int(text, 10)
        return f"{SUBMISSION_STATUS_LABELS[code]} ({code})"
    if not text:
        return "未知"
    return f"未知 ({text})"


def format_file_size(size_bytes: int) -> str:
    """Format byte size into a human-readable string."""
    if size_bytes >= 1024 * 1024:
        return f"{size_bytes / (1024 * 1024):.2f} MiB ({size_bytes:,} bytes)"
    if size_bytes >= 1024:
        return f"{size_bytes / 1024:.2f} KiB ({size_bytes:,} bytes)"
    return f"{size_bytes:,} bytes"


def _pick_first(sources: Sequence[Mapping[str, Any]], keys: Sequence[str]) -> Any:
    for source in sources:
        for key in keys:
            if key in source and source[key] is not None and source[key] != "":
                return source[key]
    return None


def extract_submission_summary(
    response_data: Mapping[str, Any],
    *,
    tag: str,
    app_id: int,
    package_name: str,
    package_size: int,
    secret: Optional[str] = None,
) -> Dict[str, str]:
    """Extract normalized summary fields from upload response and local metadata."""
    sources = [response_data]
    nested = response_data.get("data")
    if isinstance(nested, Mapping):
        sources.append(nested)

    resolved_id = _pick_first(sources, ("id", "submission_id", "app_id"))
    version = _pick_first(sources, ("version", "version_name", "app_version"))
    version_code = _pick_first(sources, ("version_code",))
    if version is not None and version_code is not None and str(version_code) not in str(version):
        version_text = f"{version} ({version_code})"
    elif version is not None:
        version_text = str(version)
    elif version_code is not None:
        version_text = str(version_code)
    else:
        version_text = "-"

    raw_status = _pick_first(sources, ("submission_status", "review_status", "audit_status", "app_status"))
    raw_edit_url = _pick_first(sources, ("edit_url", "manage_url", "submission_url", "url"))
    edit_url = str(raw_edit_url).strip() if raw_edit_url is not None else ""
    if edit_url.startswith("/"):
        edit_url = f"https://{HOST}{edit_url}"
    if not edit_url:
        edit_url = "-"

    bundle_name = _pick_first(sources, ("package_name", "bundle_name"))
    package_label = package_name
    if bundle_name is not None and str(bundle_name).strip():
        package_label = f"{package_name} ({str(bundle_name).strip()})"

    return {
        "tag": sanitize_message(tag or "-", secret=secret),
        "app_id": sanitize_message(str(resolved_id if resolved_id is not None else app_id), secret=secret),
        "package": sanitize_message(package_label, secret=secret),
        "size": format_file_size(package_size),
        "version": sanitize_message(version_text, secret=secret),
        "status": sanitize_message(format_submission_status(raw_status), secret=secret),
        "edit_url": sanitize_message(edit_url, secret=secret),
    }


def render_stdout_summary(summary: Mapping[str, str]) -> str:
    """Render concise plain-text summary for workflow logs."""
    lines = [
        "HAP Store 同步成功",
        f"发布 Tag：{summary['tag']}",
        f"应用 ID：{summary['app_id']}",
        f"安装包：{summary['package']}",
        f"文件大小：{summary['size']}",
        f"返回版本：{summary['version']}",
        f"审核状态：{summary['status']}",
        f"编辑地址：{summary['edit_url']}",
    ]
    return "\n".join(lines)


def _escape_md_cell(value: str) -> str:
    return value.replace("|", "\\|").replace("\r", " ").replace("\n", " ")


def render_markdown_summary(summary: Mapping[str, str]) -> str:
    """Render Markdown summary suitable for GITHUB_STEP_SUMMARY."""
    edit_url = summary["edit_url"]
    if edit_url.startswith(("https://", "http://")):
        edit_cell = f"[{_escape_md_cell(edit_url)}]({edit_url})"
    else:
        edit_cell = _escape_md_cell(edit_url)
    lines = [
        "### HAP Store 同步结果",
        "",
        "| 项目 | 内容 |",
        "| --- | --- |",
        f"| 发布 Tag | `{_escape_md_cell(summary['tag'])}` |",
        f"| 应用 ID | `{_escape_md_cell(summary['app_id'])}` |",
        f"| 安装包 | `{_escape_md_cell(summary['package'])}` |",
        f"| 文件大小 | {_escape_md_cell(summary['size'])} |",
        f"| 返回版本 | `{_escape_md_cell(summary['version'])}` |",
        f"| 审核状态 | {_escape_md_cell(summary['status'])} |",
        f"| 编辑地址 | {edit_cell} |",
        "",
    ]
    return "\n".join(lines)


def write_step_summary(markdown: str, env: Optional[Mapping[str, str]] = None) -> None:
    """Append Markdown summary to GITHUB_STEP_SUMMARY when configured."""
    source = os.environ if env is None else env
    summary_path = source.get("GITHUB_STEP_SUMMARY", "").strip()
    if not summary_path:
        return
    with Path(summary_path).open("a", encoding="utf-8", newline="\n") as handle:
        handle.write(markdown)


def build_parser() -> argparse.ArgumentParser:
    """Create CLI argument parser for HAP Store package updates."""
    parser = argparse.ArgumentParser(
        description=f"Sync a GitHub Release package to HAP Store ({KEY_PAGE})."
    )
    parser.add_argument("--id", required=True, dest="app_id", help="HAP Store 投稿应用 ID")
    parser.add_argument("--package", required=True, type=Path, help="本地 .hap、.app 或 .hsp 安装包路径")
    parser.add_argument("--notes-file", type=Path, help="可选的 UTF-8 Markdown 更新说明文件")
    parser.add_argument("--tag", default="", help="对应的 GitHub Release tag")
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    """CLI entrypoint: validate key with HEAD, stream-upload update, and emit summary."""
    args = build_parser().parse_args(argv)
    api_key: Optional[str] = None
    try:
        app_id = parse_app_id(args.app_id)
        api_key = read_api_key()
        _, package_size = validate_package(args.package)
        notes = read_update_notes(args.notes_file)

        verify_api_key(api_key)
        response_data = upload_package_update(
            key=api_key,
            app_id=app_id,
            package=args.package,
            update_notes=notes,
        )
        summary = extract_submission_summary(
            response_data,
            tag=args.tag,
            app_id=app_id,
            package_name=args.package.name,
            package_size=package_size,
            secret=api_key,
        )
        print(render_stdout_summary(summary))
        write_step_summary(render_markdown_summary(summary))
        return 0
    except (HapStoreError, ValueError, OSError, http.client.HTTPException) as error:
        print(f"HAP Store 同步失败：{sanitize_message(str(error), secret=api_key)}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
