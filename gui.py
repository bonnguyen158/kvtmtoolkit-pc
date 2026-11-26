import sys
import os
import sqlite3
import winreg
import urllib.request
import queue
import hashlib
import json
import threading
import logging
import importlib.util
import subprocess

# [CRITICAL FIX] Ngăn chặn Crash to Desktop khi các thư viện (hoặc code) cố print ra Console trong bản build .exe
if sys.stdout is None:
    sys.stdout = open(os.devnull, "w")
if sys.stderr is None:
    sys.stderr = open(os.devnull, "w")

# Xác định thư mục chứa file chạy (.exe hoặc .py)
if getattr(sys, 'frozen', False):
    exe_dir = os.path.dirname(sys.executable)
else:
    exe_dir = os.path.dirname(os.path.abspath(__file__))

if "--startup-manager" in sys.argv:
    # Cần set sys.path để import từ scripts
    sys.path.insert(0, exe_dir)
    import startup_manager # type: ignore
    action = sys.argv[2] if len(sys.argv) > 2 else ""
    if action == "enable":
        user = sys.argv[3] if len(sys.argv) > 3 else ""
        pwd = sys.argv[4] if len(sys.argv) > 4 else ""
        startup_manager.enable(user, pwd)
    elif action == "disable":
        startup_manager.disable()
    sys.exit(0)

sys.path.insert(0, exe_dir)
sys.path.insert(1, os.path.join(exe_dir, "_internal")) # Chỉ trỏ duy nhất vào _internal để ẩn hoàn toàn logic
sys.path.insert(2, os.path.join(exe_dir, "_internal", "scripts")) # Thêm đường dẫn scripts để import trực tiếp các kịch bản
sys.path.insert(3, os.path.join(exe_dir, "_internal", "scripts", "core")) # Thêm thư mục core để nạp bot_core

# Dọn dẹp các file .old còn sót lại sau khi cập nhật
import glob
for old_file in glob.glob(os.path.join(exe_dir, "**", "*.old"), recursive=True):
    try: os.remove(old_file)
    except: pass

# [QUAN TRỌNG] HACK Hệ thống nạp module (Import System) của Python:
import importlib.util

class TargetedDiskImporter:
    def find_spec(self, fullname, path, target=None):
        module_path = fullname.replace(".", os.sep)
        
        # Nếu import dạng package (vd: scripts.core.bot_core)
        if fullname == "scripts" or fullname.startswith("scripts."):
            possible_dirs = [os.path.join(exe_dir, "_internal")]
        else:
            # Nếu import dạng top-level (vd: import bot_core)
            possible_dirs = [
                os.path.join(exe_dir, "_internal", "scripts"),
                os.path.join(exe_dir, "_internal", "scripts", "core")
            ]
        
        for d in possible_dirs:
            pyd_path = os.path.join(d, module_path + ".pyd")
            py_path = os.path.join(d, module_path + ".py")
            init_py_path = os.path.join(d, module_path, "__init__.py")
            
            # Thay vì dùng PathFinder (bị PyInstaller làm nhiễu), dùng trực tiếp spec_from_file_location
            if os.path.exists(pyd_path):
                return importlib.util.spec_from_file_location(fullname, pyd_path)
            elif os.path.exists(py_path):
                return importlib.util.spec_from_file_location(fullname, py_path)
            elif os.path.exists(init_py_path):
                spec = importlib.util.spec_from_file_location(fullname, init_py_path)
                spec.submodule_search_locations = [os.path.dirname(init_py_path)]
                return spec
                
        return None

sys.meta_path.insert(0, TargetedDiskImporter())

if __name__ == "__main__":
    try:
        # Tự động nạp não bộ (bootstrap) từ bên trong _internal ra để chạy
        import scripts.core.main_bootstrap as bootstrap
        bootstrap.run_gui(exe_dir)
    except Exception as e:
        recovered = False
        try:
            from scripts.core.crash_recovery import handle_crash_recovery
            recovered = handle_crash_recovery(exe_dir, e)
        except Exception:
            pass

        if not recovered:
            import traceback
            with open(os.path.join(exe_dir, "crash_log.txt"), "w", encoding="utf-8") as f:
                f.write("Lỗi khởi động hệ thống lõi!\n")
                f.write(traceback.format_exc())
            
            # Thử hiển thị hộp thoại cảnh báo lỗi
            try:
                import ctypes
                ctypes.windll.user32.MessageBoxW(0, f"Lỗi khởi động!\nXem chi tiết tại: crash_log.txt\n\n{str(e)}", "KVTM Toolkit - Error", 0x10)
            except:
                pass
