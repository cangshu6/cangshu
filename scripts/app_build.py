import json
import os
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUNDLED_DIRECTORY = ROOT / 'native' / 'core' / 'bundled'
MODULE_FILES = ('manifest.json', 'main.js')
ENVIRONMENT_DEFINES = ['PROJECT_URL', 'TELEGRAM_GROUP_URL', 'TELEGRAM_CHANNEL_URL']


class AppBuild:
    slug = 'hopeapp'
    display_name = 'Hope'
    # 桌面同手機顯示名一致用 Hope；安裝包 AppName 跟 display_name，
    # AppId 用 bundle_identifier（com.hopeapp.app）唔變，覆蓋升級唔裝多份。
    mobile_display_name = 'Hope'

    @property
    def bundle_identifier(self):
        return os.environ.get('PACKAGE_NAME', '').strip() or 'com.hopeapp.app'

    @property
    def flutter_arguments(self):
        arguments = []
        for name in ENVIRONMENT_DEFINES:
            value = os.environ.get(name, '').strip()
            if value:
                arguments.append(f'--dart-define={name}={value}')
        return arguments

    @property
    def go_arguments(self):
        return ['-ldflags=' + self.linker_flags]

    @property
    def linker_flags(self):
        flags = '-s -w'
        update_server = os.environ.get('UPDATE_SERVER_URL', '').strip()
        if update_server:
            flags += ' -X duanjuapp/native/core.nativeUpdateServer=' + update_server
        project = os.environ.get('PROJECT_URL', '').strip()
        if project:
            flags += ' -X duanjuapp/native/core.nativeProjectURL=' + project
        return flags


app = AppBuild()


def prepare_bundled_modules(extra=()):
    BUNDLED_DIRECTORY.mkdir(parents=True, exist_ok=True)
    items = [item for item in [*os.environ.get('BUNDLED_MODULES', '').split(','), *extra] if item.strip()]
    if not items:
        # 未指定 BUNDLED_MODULES/--bundle：保留 repo 內 native/core/bundled
        # 現有模組（CI workflow 冇傳參數時就靠呢份）。以前呢度會無條件
        # 清空目錄再乜都唔複製，令 +166/+167 個安裝包 embed 咗零個
        # 內置模組，新裝 app 乜都冇。
        kept = sorted(child.name for child in BUNDLED_DIRECTORY.iterdir() if child.is_dir())
        print(f'内置模块（沿用 repo bundled 目錄）：{"、".join(kept) if kept else "（無）"}', flush=True)
        return
    for child in BUNDLED_DIRECTORY.iterdir():
        if child.name != '.gitkeep':
            if child.is_dir():
                shutil.rmtree(child)
            else:
                child.unlink()
    for item in items:
        source = Path(item.strip())
        if not source.is_absolute():
            source = ROOT / source
        missing = [name for name in MODULE_FILES if not (source / name).is_file()]
        if missing:
            raise SystemExit(f'内置模块 {source} 缺少 {"、".join(missing)}')
        manifest = json.loads((source / 'manifest.json').read_text(encoding='utf-8'))
        target = BUNDLED_DIRECTORY / manifest['id']
        target.mkdir()
        for name in MODULE_FILES:
            shutil.copy2(source / name, target / name)
        print(f'内置模块：{manifest["id"]} {manifest.get("version", "")}', flush=True)
