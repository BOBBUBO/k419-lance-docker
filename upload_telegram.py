#!/usr/bin/env python3
"""
Upload kernel build artifacts to Telegram via the Bot API.

Reads credentials from a .env file (TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID,
TELEGRAM_ENABLED) and sends the flashable zip, kernel image and checksums as
separate documents to the configured chat.

Usage:
    .venv/bin/python upload_telegram.py --env .env --artifacts out/artifacts
    .venv/bin/python upload_telegram.py --token <bot-token> --chat-id <id> \
        --artifacts out/artifacts
"""

import argparse
import asyncio
import logging
import os
import sys
from pathlib import Path

try:
    from telegram import Bot
    from telegram.error import TelegramError
except ImportError as exc:  # pragma: no cover
    print(f"error: python-telegram-bot is not installed: {exc}", file=sys.stderr)
    sys.exit(2)

LOG = logging.getLogger("telegram_upload")

# Telegram bot document limit is 50 MB. vmlinux (~450 MB) is intentionally
# skipped; everything else produced by this build is well under the limit.
MAX_FILE_SIZE = 50 * 1024 * 1024

ARTIFACT_CANDIDATES = [
    "AnyKernel3-*.zip",
    "*.zip",
    "Image.gz-dtb-*",
    "SHA256SUMS",
    "config-*",
    "System.map-*",
]


def load_env(path):
    """Parse a simple KEY=VALUE .env file (no python-dotenv dependency)."""
    env = {}
    if not path or not os.path.exists(path):
        return env
    with open(path, "r", encoding="utf-8") as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, _, value = line.partition("=")
            key = key.strip()
            value = value.strip().strip('"').strip("'")
            if key:
                env[key] = value
    return env


def find_artifacts(artifacts_dir):
    """Return a prioritized list of artifact files to upload."""
    artifacts_dir = Path(artifacts_dir)
    found = []
    for pattern in ARTIFACT_CANDIDATES:
        for path in sorted(artifacts_dir.glob(pattern)):
            if path.is_file():
                found.append(path)
    # De-duplicate while preserving order
    seen = set()
    unique = []
    for path in found:
        if path not in seen:
            seen.add(path)
            unique.append(path)
    return unique


def caption_for(path, prefix):
    return f"{prefix} — {path.name}"


async def send_file(bot, chat_id, path, prefix):
    """Send a single document. Returns True on success."""
    size = path.stat().st_size
    if size > MAX_FILE_SIZE:
        LOG.warning("skipping %s: %d bytes exceeds %d MB limit", path, size,
                    MAX_FILE_SIZE // (1024 * 1024))
        return False
    with open(path, "rb") as fh:
        await bot.send_document(
            chat_id=chat_id,
            document=fh,
            filename=path.name,
            caption=caption_for(path, prefix),
        )
    LOG.info("uploaded %s (%d bytes)", path.name, size)
    return True


async def run_upload(token, chat_id, artifacts_dir, prefix):
    bot = Bot(token=token)
    try:
        # Announce the build first so files land under one banner message.
        try:
            await bot.send_message(
                chat_id=chat_id,
                text=(f"{prefix}: build complete\n"
                      f"Artifacts directory: `{artifacts_dir}`"),
                parse_mode="Markdown",
            )
        except TelegramError as exc:
            LOG.warning("could not send announcement: %s", exc)

        files = find_artifacts(artifacts_dir)
        if not files:
            LOG.warning("no artifacts found in %s", artifacts_dir)
            return 0

        failures = 0
        for path in files:
            try:
                if not await send_file(bot, chat_id, path, prefix):
                    failures += 1
            except TelegramError as exc:
                LOG.error("failed to upload %s: %s", path.name, exc)
                failures += 1

        if failures:
            LOG.error("%d file(s) failed to upload", failures)
            return 1
        LOG.info("all %d artifact(s) uploaded", len(files))
        return 0
    finally:
        await bot.shutdown()


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Upload kernel build artifacts to Telegram.")
    parser.add_argument("--env", default=".env",
                        help="path to .env file (default: .env)")
    parser.add_argument("--artifacts", required=True,
                        help="directory containing build artifacts")
    parser.add_argument("--token", default=None,
                        help="Telegram bot token (overrides .env)")
    parser.add_argument("--chat-id", default=None,
                        help="Telegram chat id (overrides .env)")
    parser.add_argument("--prefix", default="Droidspaces Kernel Build",
                        help="caption prefix for uploads")
    args = parser.parse_args(argv)

    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(message)s")

    env = load_env(args.env)

    enabled = (args.token is not None) or env.get("TELEGRAM_ENABLED", "0")
    if str(enabled).lower() not in ("1", "true", "yes", "on"):
        LOG.info("Telegram upload disabled (TELEGRAM_ENABLED != 1)")
        return 0

    token = args.token or env.get("TELEGRAM_BOT_TOKEN", "")
    chat_id = args.chat_id or env.get("TELEGRAM_CHAT_ID", "")
    if not token or not chat_id:
        LOG.error("TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID are required")
        return 2

    artifacts_dir = args.artifacts
    if not os.path.isdir(artifacts_dir):
        LOG.error("artifacts directory not found: %s", artifacts_dir)
        return 2

    return asyncio.run(
        run_upload(token, chat_id, artifacts_dir, args.prefix))


if __name__ == "__main__":
    sys.exit(main())
