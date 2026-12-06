# Love Journal - a private journal + blog + real-time interaction platform for couples.
# Copyright (C) 2026 Love Journal Contributors
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published
# by the Free Software Foundation, version 3 of the License.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""恢复上传文件的原子发布与目录冲突处理（CodeRabbit PR#7 server findings）。

- 拷贝必须写临时文件、完成后才发布，失败不留残缺文件（否则重试按“已存在”跳过）；
- 归档目录与服务器既有文件冲突时跳过整个子树并计入 skipped，而不是让恢复崩溃。
"""
from __future__ import annotations

import asyncio
import io
import json
import unittest
import zipfile
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.api.v1 import export as export_module
from app.api.v1.export import BACKUP_SCHEMA_VERSION, restore_backup
from app.db.base import Base
from app.models.user import User, UserRole
from fastapi import UploadFile


def _build_zip(files: dict[str, bytes]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr("data.json", json.dumps({"meta": {"schema_version": BACKUP_SCHEMA_VERSION}}))
        for name, payload in files.items():
            zf.writestr(name, payload)
    return buf.getvalue()


class RestoreUploadsAtomicityTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = TemporaryDirectory()
        self.uploads_root = Path(self.tmp.name) / "uploads"
        self.uploads_root.mkdir()
        engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(bind=engine)
        self.db = sessionmaker(bind=engine)()
        self.user = User(
            uid="restore-operator",
            username="restore_op",
            nickname="Op",
            role=UserRole.partner_a,
            password_hash="x",
        )
        self.db.add(self.user)
        self.db.commit()
        patcher = patch.object(export_module, "UPLOADS_ROOT", self.uploads_root)
        patcher.start()
        self.addCleanup(patcher.stop)
        history_patcher = patch.object(export_module, "_append_history", lambda record: None)
        history_patcher.start()
        self.addCleanup(history_patcher.stop)

    def tearDown(self) -> None:
        self.db.close()
        self.tmp.cleanup()

    def _restore(self, zip_bytes: bytes) -> dict:
        upload = UploadFile(file=io.BytesIO(zip_bytes), filename="backup.zip")
        return asyncio.run(restore_backup(file=upload, db=self.db, current_user=self.user))

    def _leftover_tmp_files(self) -> list[str]:
        return [p.name for p in self.uploads_root.rglob("*") if p.name.endswith(".restore-tmp")]

    def test_partial_copy_leaves_no_truncated_file_and_retry_completes(self) -> None:
        zip_bytes = _build_zip({"uploads/photo.jpg": b"full-content-0123456789"})
        real_copy2 = export_module.shutil.copy2

        def flaky_copy2(src, dst, *args, **kwargs):
            # 模拟真实 shutil.copy2 中途写失败：目标已被写入残缺数据后抛出。
            Path(str(dst)).write_bytes(b"trunc")
            raise OSError("disk full mid copy")

        with patch.object(export_module.shutil, "copy2", new=flaky_copy2):
            with self.assertRaises(OSError):
                self._restore(zip_bytes)

        published = self.uploads_root / "photo.jpg"
        self.assertFalse(published.exists())
        self.assertEqual(self._leftover_tmp_files(), [])

        # 重试必须能真正补齐文件——残缺文件曾按“已存在”被跳过。
        with patch.object(export_module.shutil, "copy2", new=real_copy2):
            result = self._restore(zip_bytes)
        self.assertTrue(result["ok"])
        self.assertEqual(published.read_bytes(), b"full-content-0123456789")

    def test_existing_file_is_never_overwritten(self) -> None:
        # 恢复走上传同款扩展名白名单，用例里的媒体用 .jpg/.png 才不会被拒绝。
        (self.uploads_root / "keep.jpg").write_bytes(b"server-original")
        zip_bytes = _build_zip({
            "uploads/keep.jpg": b"archive-version",
            "uploads/new.jpg": b"fresh",
        })
        result = self._restore(zip_bytes)
        self.assertTrue(result["ok"])
        self.assertEqual((self.uploads_root / "keep.jpg").read_bytes(), b"server-original")
        self.assertEqual((self.uploads_root / "new.jpg").read_bytes(), b"fresh")
        self.assertEqual(result["skipped_uploads"], 1)
        self.assertEqual(result["rejected_uploads"], 0)

    def test_destination_file_blocking_archive_dir_skips_subtree(self) -> None:
        # 服务器上 uploads/articles 是个文件，归档里却是目录：跳过子树而非崩溃。
        (self.uploads_root / "articles").write_bytes(b"an unrelated file")
        zip_bytes = _build_zip({
            "uploads/articles/photo.jpg": b"nested",
            "uploads/articles/deep/more.bin": b"deeper",
            "uploads/survivor.png": b"ok",
        })
        result = self._restore(zip_bytes)
        self.assertTrue(result["ok"])
        self.assertEqual((self.uploads_root / "articles").read_bytes(), b"an unrelated file")
        self.assertFalse((self.uploads_root / "articles" / "photo.jpg").exists())
        self.assertEqual((self.uploads_root / "survivor.png").read_bytes(), b"ok")
        # 两个被阻塞子树内的文件都计入 skipped（在扩展名判定之前），正常目录继续合并。
        self.assertEqual(result["skipped_uploads"], 2)
        self.assertEqual(result["rejected_uploads"], 0)
        self.assertEqual(self._leftover_tmp_files(), [])

    def test_posix_not_a_directory_also_skips_subtree(self) -> None:
        # 同名文件阻塞目录时，Windows 抛 FileExistsError，POSIX 递归创建父目录抛
        # NotADirectoryError（errno 20）。这里强制模拟 Linux 行为，保证跳过分支
        # 在生产运行的平台上同样生效，而不是只在开发机上通过。
        zip_bytes = _build_zip({
            "uploads/articles/photo.jpg": b"nested",
            "uploads/survivor.jpg": b"ok",
        })
        real_mkdir = Path.mkdir
        blocked = self.uploads_root / "articles"

        def posix_mkdir(target, *args, **kwargs):
            if target == blocked:
                raise NotADirectoryError(20, "Not a directory", str(target))
            return real_mkdir(target, *args, **kwargs)

        with patch.object(Path, "mkdir", posix_mkdir):
            result = self._restore(zip_bytes)

        self.assertTrue(result["ok"])
        self.assertFalse((self.uploads_root / "articles" / "photo.jpg").exists())
        self.assertEqual((self.uploads_root / "survivor.jpg").read_bytes(), b"ok")
        self.assertEqual(result["skipped_uploads"], 1)
        self.assertEqual(self._leftover_tmp_files(), [])


if __name__ == "__main__":
    unittest.main()
