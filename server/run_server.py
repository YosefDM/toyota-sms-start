import os
for line in open(".env", encoding="utf-8"):
    line = line.strip()
    if "=" in line and not line.startswith("#"):
        k, v = line.split("=", 1)
        os.environ[k] = v
import uvicorn
uvicorn.run("app:app", host="127.0.0.1", port=8080, log_level="info")
