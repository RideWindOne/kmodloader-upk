#!/usr/bin/env python3
"""把 docker-archive tar 直接推到 Docker Hub（不需要 docker 守护进程，只用标准库）。

用法: push_oci.py <tar> <repo> <tag...>
凭据: 环境变量 DH_USER / DH_PAT
层按未压缩 tar 上传（docker save 的原始形态），mediaType 用 diff.tar。
"""
import base64
import hashlib
import json
import os
import sys
import tarfile
import urllib.error
import urllib.parse
import urllib.request

REG = "https://registry-1.docker.io"
AUTH = "https://auth.docker.io/token"


def sha256_file(path):
    h = hashlib.sha256()
    size = 0
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
            size += len(chunk)
    return h.hexdigest(), size


def req(method, url, data=None, headers=None, timeout=300):
    r = urllib.request.Request(url, data=data, method=method)
    for k, v in (headers or {}).items():
        r.add_header(k, v)
    try:
        with urllib.request.urlopen(r, timeout=timeout) as resp:
            return resp.status, dict(resp.headers), resp.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


def token_for(repo, user, pat):
    basic = base64.b64encode(f"{user}:{pat}".encode()).decode()
    q = urllib.parse.urlencode(
        {"service": "registry.docker.io", "scope": f"repository:{repo}:push,pull"}
    )
    code, _, body = req("GET", f"{AUTH}?{q}", headers={"Authorization": f"Basic {basic}"})
    if code != 200:
        raise SystemExit(f"取 token 失败: {code} {body[:200]!r}")
    return json.loads(body)["token"]


def main():
    tar_path, repo = sys.argv[1], sys.argv[2]
    tags = sys.argv[3:]
    user, pat = os.environ["DH_USER"], os.environ["DH_PAT"]

    work = os.path.join(os.path.dirname(os.path.abspath(tar_path)), "_oci_tmp")
    os.makedirs(work, exist_ok=True)

    with tarfile.open(tar_path) as tf:
        manifest = json.load(tf.extractfile("manifest.json"))[0]
        cfg_bytes = tf.extractfile(manifest["Config"]).read()
        layers = manifest["Layers"]
        extracted = []
        for i, lname in enumerate(layers):
            dst = os.path.join(work, f"l{i}.tar")
            if not (os.path.exists(dst) and os.path.getsize(dst) > 0):
                with open(dst, "wb") as out, tf.extractfile(lname) as src:
                    while True:
                        b = src.read(1 << 20)
                        if not b:
                            break
                        out.write(b)
            extracted.append(dst)

    cfg_digest = "sha256:" + hashlib.sha256(cfg_bytes).hexdigest()
    tok = token_for(repo, user, pat)
    H = {"Authorization": f"Bearer {tok}"}

    def has_blob(d):
        code, _, _ = req("HEAD", f"{REG}/v2/{repo}/blobs/{d}", headers=H, timeout=60)
        return code == 200

    def put_blob(d, path=None, data=None):
        if has_blob(d):
            print(f"  blob 已存在 {d[:19]}…")
            return
        code, hd, body = req("POST", f"{REG}/v2/{repo}/blobs/uploads/", data=b"", headers=H, timeout=60)
        if code not in (201, 202):
            raise SystemExit(f"开上传失败: {code} {body[:200]!r}")
        loc = hd.get("Location") or hd.get("location")
        if loc.startswith("/"):
            loc = "https://" + urllib.parse.urlparse(REG).netloc + loc
        sep = "&" if "?" in loc else "?"
        url = f"{loc}{sep}digest={d}"
        hh = dict(H)
        hh["Content-Type"] = "application/octet-stream"
        if path:
            size = os.path.getsize(path)
            hh["Content-Length"] = str(size)
            with open(path, "rb") as f:
                code, _, body = req("PUT", url, data=f, headers=hh, timeout=3600)
        else:
            hh["Content-Length"] = str(len(data))
            code, _, body = req("PUT", url, data=data, headers=hh, timeout=600)
        if code not in (201, 202, 204):
            raise SystemExit(f"上传层失败: {code} {body[:300]!r}")
        print(f"  上传完成 {d[:19]}…")

    put_blob(cfg_digest, data=cfg_bytes)
    layer_desc = []
    for p in extracted:
        d, size = sha256_file(p)
        dg = "sha256:" + d
        print(f"  层 {os.path.basename(p)} {size/1048576:.1f}MB")
        put_blob(dg, path=p)
        layer_desc.append(
            {
                "mediaType": "application/vnd.docker.image.rootfs.diff.tar",
                "size": size,
                "digest": dg,
            }
        )

    mani = {
        "schemaVersion": 2,
        "mediaType": "application/vnd.docker.distribution.manifest.v2+json",
        "config": {
            "mediaType": "application/vnd.docker.container.image.v1+json",
            "size": len(cfg_bytes),
            "digest": cfg_digest,
        },
        "layers": layer_desc,
    }
    body = json.dumps(mani).encode()
    for t in tags:
        code, hd, resp = req(
            "PUT",
            f"{REG}/v2/{repo}/manifests/{t}",
            data=body,
            headers={
                **H,
                "Content-Type": "application/vnd.docker.distribution.manifest.v2+json",
            },
            timeout=180,
        )
        if code not in (201, 202):
            raise SystemExit(f"提交 manifest 失败: {code} {resp[:300]!r}")
        print(f"  manifest {repo}:{t} -> {hd.get('Docker-Content-Digest')}")

    cfg = json.loads(cfg_bytes)
    print("架构:", cfg.get("architecture"), "created:", cfg.get("created"))


if __name__ == "__main__":
    main()
