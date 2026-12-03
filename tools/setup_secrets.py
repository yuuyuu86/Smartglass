#!/usr/bin/env python3
"""Wi-Fi情報を入力して firmware/SmartGlassesXIAO/secrets.h を作る。

パスワードは画面に表示せず、secrets.h(Gitの管理外)にだけ書く。
接続トークンは自動で作り、アプリに貼り付けられるようクリップボードへ入れる。
"""
import argparse
import getpass
import os
import secrets
import subprocess
import sys
from pathlib import Path

default = Path(__file__).resolve().parent.parent / "firmware/SmartGlassesXIAO/secrets.h"
parser = argparse.ArgumentParser()
parser.add_argument("--ssid", help="Wi-Fi名。省略すると入力を求める")
parser.add_argument("--out", type=Path, default=default)
args = parser.parse_args()
out = args.out


def quote(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


ssid = args.ssid or input("2.4GHzのWi-Fi名(SSID): ").strip()
password = getpass.getpass("Wi-Fiのパスワード(表示されません): ")
if not ssid or not password:
    sys.exit("Wi-Fi名とパスワードの両方が必要です。何も変更していません。")
token = secrets.token_hex(16)
body = f"#pragma once\n#define WIFI_SSID {quote(ssid)}\n#define WIFI_PASSWORD {quote(password)}\n#define GLASSES_TOKEN {quote(token)}\n"
fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    f.write(body)
os.chmod(out, 0o600)
subprocess.run(["pbcopy"], input=token.encode(), check=True)
print("保存しました。接続トークンをコピーしたので、アプリの 設定 > スマートグラス > 接続トークン に貼り付けてEnterを押してください。")
