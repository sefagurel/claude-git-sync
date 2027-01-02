import json
import fcntl
import os
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import two_macs as t
from two_macs import ACCOUNT, ACCOUNT2, BINARY, ORGANIZATION, ORGANIZATION2, Mac, blob, check, content, lines, parts_of, tree

S1, S2, S3, S4 = (f"cccccccc-0000-4000-8000-00000000000{n}" for n in range(1, 5))
U1, U2, U3 = (f"dddddddd-0000-4000-8000-00000000000{n}" for n in range(1, 4))
S5, S6 = (f"cccccccc-0000-4000-8000-00000000000{n}" for n in (5, 6))
U4, U5, U6 = (f"dddddddd-0000-4000-8000-00000000000{n}" for n in (4, 5, 6))
ORGANIZATION3 = "55555555-5555-4555-8555-555555555555"


def remote(base):
    repo = base / "remote.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(repo)], check=True)
    for key, value in (("uploadpack.allowFilter", "true"), ("uploadpack.allowAnySHA1InWant", "true"), ("receive.autogc", "false"), ("gc.auto", "0"), ("maintenance.auto", "false")):
        subprocess.run(["git", "-C", str(repo), "config", key, value], check=True)


def fresh(base, *names):
    base.mkdir(parents=True)
    remote(base)
    macs = [Mac(base, name, name.lower(), f"Mac-{name[-1]}") for name in names]
    macs[0].command("init-repo")
    return macs


def demo(mac):
    return mac.key + "-Projects-demo"


def start(mac, session, uuid, **fields):
    mac.write(mac.transcript(demo(mac), session), lines(f"bas-{session[-1]}", 4))
    values = {"cliSessionId": session, "cwd": mac.home + "/Projects/demo", "title": "Oturum", "titleSource": "auto", "lastActivityAt": 100, "completedTurns": 1}
    values.update(fields)
    mac.record(uuid, **values)


def second(mac, uuid):
    path = mac.second() / f"local_{uuid}.json"
    return json.loads(path.read_text()) if path.exists() else None


def put(mac, uuid, data):
    mac.write(mac.second() / f"local_{uuid}.json", json.dumps(data).encode())


def both_accounts(*macs):
    a = macs[0]
    a.second().mkdir(parents=True, exist_ok=True)
    a.sync()
    for row in list(a.rows().values()):
        if row["depth"] == 0:
            a.assign(row["id"], ACCOUNT2, "on")
    a.sync()
    for mac in macs[1:]:
        mac.sync()


def family(mac):
    start(mac, S3, U3, title="Üst")
    start(mac, S1, U1, title="Başka")
    mac.write(mac.transcript(demo(mac), S2), lines("alt", 4))
    mac.record(U2, cliSessionId=S2, cwd=mac.home + "/Projects/demo", title="Alt", titleSource="auto", lastActivityAt=200, completedTurns=1,
               spawnedFrom={"sessionId": f"local_{U3}", "sideSession": True}, displayParentSessionId=f"local_{U3}")


def quiet(*macs):
    reports = [mac.sync() for mac in macs]
    check(all(r["recordsSent"] == 0 and r["recordsUpdated"] == 0 and r["recordsShared"] == 0 and r["recordsForked"] == 0
              and r["uploadedFiles"] == 0 and r["downloadedFiles"] == 0 for r in reports), f"sonunda durulmalı: {reports}")


def run(mac, *arguments):
    command = [str(BINARY), "--cli", *arguments, "--root", str(mac.root), "--home", mac.home, "--remote", mac.remote, "--host", mac.host, "--claude", "closed"]
    return subprocess.run(command, capture_output=True, text=True)


def recreated(base):
    a, = fresh(base, "MacA")
    start(a, S1, U1, title="Çıkarılacak")
    a.sync()
    a.assign(S1, ACCOUNT, "off")
    check(a.sync()["removalsSent"] == 1, "çıkarma işareti gitmeli")
    shutil.rmtree(base / "remote.git")
    remote(base)
    a.command("init-repo")
    report = a.sync()
    check(report["recordsRestored"] == 0 and not (a.records / f"local_{U1}.json").exists(), f"aynı adla yeniden açılan boş repoda çıkarılan oturum geri gelmemeli: {report['recordsRestored']}")
    check(report["removalsSent"] == 1 and parts_of(base, f"desktop/{ACCOUNT}/{ORGANIZATION}/removed_{U1}.json") != [], "yeni repoya çıkarma işareti yeniden gitmeli")
    check(any(name.startswith(f"projects/_home-Projects-demo/{S1}.jsonl/") for name in tree(base)), "döküm yeni repoya yeniden gitmeli")
    print("E1 aynı adla yeniden açılan repo çıkarılanları geri getirmez: tamam")


def foreign(base):
    base.mkdir(parents=True)
    remote(base)
    work = base / "kod"
    subprocess.run(["git", "init", "-q", "-b", "main", str(work)], check=True)
    (work / "README.md").write_text("# Kod\n")
    (work / "src").mkdir()
    (work / "src" / "main.swift").write_text("print(1)\n")
    identity = ["-c", "user.name=Deneme", "-c", "user.email=deneme@ornek.invalid"]
    subprocess.run(["git", "-C", str(work), *identity, "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(work), *identity, "commit", "-q", "-m", "kod"], check=True)
    subprocess.run(["git", "-C", str(work), "push", "-q", str(base / "remote.git"), "main"], check=True)
    a = Mac(base, "MacA", "maca", "Mac-A")
    start(a, S1, U1)
    done = run(a, "init-repo")
    check(done.returncode != 0 and "Claude Git Sync'in reposu değil" in done.stdout + done.stderr, f"kod reposuna şablon konmamalı: {done.returncode} {done.stdout}{done.stderr}")
    done = run(a, "sync", "--json")
    check(done.returncode != 0 and "Claude Git Sync'in reposu değil" in done.stdout + done.stderr, f"kod reposuna eşitleme yapılmamalı: {done.returncode} {done.stdout}{done.stderr}")
    check(sorted(tree(base)) == ["README.md", "src/main.swift"], f"kod reposuna hiçbir şey yazılmamalı: {tree(base)}")
    starter = base / "baslangic"
    starter.mkdir()
    remote(starter)
    work = starter / "kod"
    subprocess.run(["git", "init", "-q", "-b", "main", str(work)], check=True)
    (work / "README.md").write_text("# Benim notum\n")
    subprocess.run(["git", "-C", str(work), *identity, "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(work), *identity, "commit", "-q", "-m", "ilk"], check=True)
    subprocess.run(["git", "-C", str(work), "push", "-q", str(starter / "remote.git"), "main"], check=True)
    b = Mac(starter, "MacB", "macb", "Mac-B")
    start(b, S1, U1)
    done = run(b, "init-repo")
    text = blob(starter, "README.md").decode()
    check(done.returncode == 0 and "# Benim notum" in text and "Bu depoyu Claude Git Sync yazar" in text, f"yalnız README'li yeni repoda README korunup şablon eklenmeli: {done.stderr}")
    check(b.sync()["uploadedFiles"] >= 1, "yalnız README'li repoya eşitleme yapılabilmeli")
    print("E2 bu uygulamanın olmayan dolu repo reddedilir, yalnız README'li repo kullanılır: tamam")


def detached(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Üst")
    a.write(a.transcript(demo(a), S2), lines("alt", 4))
    a.record(U2, cliSessionId=S2, cwd=a.home + "/Projects/demo", title="Alt", titleSource="auto", lastActivityAt=200, completedTurns=1,
             spawnedFrom={"sessionId": f"local_{U1}", "sideSession": True}, displayParentSessionId=f"local_{U1}")
    a.second().mkdir(parents=True, exist_ok=True)
    a.sync()
    a.assign(S1, ACCOUNT2, "on")
    a.sync()
    b.sync()
    check(second(b, U1) is not None and second(b, U2) is not None, "iki oturum iki hesapta olmalı")
    a.config(ACCOUNT2)
    data = a.read_record(U2)
    data["lineageDetached"] = True
    data["lineageDetachedBy"] = "user"
    data.pop("displayParentSessionId", None)
    a.write(a.records / f"local_{U2}.json", json.dumps(data).encode())
    report = a.sync(claude="open")
    check(report["recordsSent"] >= 1 and report["recordsWaiting"] >= 1 and second(a, U2).get("displayParentSessionId") == f"local_{U1}",
          f"Claude öteki hesapla açıkken ayırma o hesaba yazılmamalı: {report['recordsWaiting']}")
    row = a.rows()[S2]
    check(row["parent"] == S1 and row["detached"] == [ACCOUNT], f"tablo ayrılan hesabı bilmeli: {row}")
    a.assign(S1, ACCOUNT, "off")
    check(not (a.records / f"local_{U1}.json").exists() and (a.records / f"local_{U2}.json").exists(), "o hesapta ayrılmış alt oturum üst oturumla birlikte çıkarılmamalı")
    a.assign(S1, ACCOUNT, "on")
    a.config(None)
    report = a.sync()
    check(report["recordsShared"] >= 1 and second(a, U2).get("lineageDetached") is True and "displayParentSessionId" not in second(a, U2),
          f"Claude kapanınca ayırma öteki hesaba da işlenmeli: {report['recordsShared']}")
    b.sync()
    check(b.read_record(U2).get("lineageDetached") is True and second(b, U2).get("lineageDetached") is True, "ayırma öbür Mac'e, iki hesapta da gitmeli")
    a.rewrite(U1, title="Yeni ad", titleSource="user")
    b.rewrite(U1, model="m2")
    a.sync()
    b.sync()
    a.sync()
    for mac in (a, b):
        got = mac.read_record(U1)
        check(got["title"] == "Yeni ad" and got["model"] == "m2", f"iki Mac'teki farklı alan değişikliği birlikte kalmalı: {mac.host} {got.get('title')} {got.get('model')}")
        check(second(mac, U1)["title"] == "Yeni ad", f"ad öteki hesaba da işlenmeli: {mac.host}")
    quiet = [mac.sync() for mac in (a, b)]
    check(all(r["recordsSent"] == 0 and r["recordsUpdated"] == 0 and r["recordsShared"] == 0 for r in quiet), f"sonunda durulmalı: {quiet}")
    print("E3 ayırma ve ad her Mac'e ve her hesaba gider, iki Mac'in farklı değişikliği birleşir: tamam")


def cleared(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Sohbet", lastActivityAt=1000, completedTurns=2)
    a.sync()
    b.sync()
    a.write(a.transcript(demo(a), S2), lines("temiz", 3, day=2))
    a.rewrite(U1, cliSessionId=S2, priorCliSessionIds=[S1], priorCliSessionLeftAt={S1: 2000}, lastActivityAt=3000)
    a.sync()
    b.append(b.transcript(demo(b), S1), lines("devam", 2, day=3))
    b.rewrite(U1, lastActivityAt=5000, completedTurns=3)
    report = b.sync()
    forks = b.fork_records(U1)
    check(report["recordsForked"] == 1 and len(forks) == 1 and forks[0]["cliSessionId"] == S2 and "Mac-A çatalı" in forks[0]["title"],
          f"/clear sonrası ayrılan taraf çatal kaydı olmalı: {report['recordsForked']} {forks}")
    check(b.read_record(U1)["cliSessionId"] == S1, "son devam eden taraf yerinde kalmalı")
    a.sync()
    check(a.read_record(U1)["cliSessionId"] == S1 and [f["cliSessionId"] for f in a.fork_records(U1)] == [S2], "öbür Mac'te de iki oturum olmalı")
    quiet = [mac.sync() for mac in (a, b)]
    check(all(r["recordsForked"] == 0 and r["recordsSent"] == 0 and r["recordsUpdated"] == 0 for r in quiet), f"çataldan sonra durulmalı: {quiet}")
    print("E4 /clear sonrası iki Mac'te ayrılan kayıt çatal olur: tamam")


def deleted_then_added(base):
    a, c = fresh(base, "MacA", "MacC")
    start(a, S1, U1)
    a.sync()
    c.sync()
    check(c.transcript(demo(c), S1).exists(), "döküm öbür Mac'e inmeli")
    (c.records / f"local_{U1}.json").unlink()
    c.transcript(demo(c), S1).unlink()
    (c.records / f"deleted_{U1}").write_text(str(int(time.time() * 1000)))
    check(c.sync()["removalsSent"] == 1, "Claude'da silme o hesapta çıkarma olarak gitmeli")
    a.sync()
    a.second().mkdir(parents=True, exist_ok=True)
    a.assign(S1, ACCOUNT2, "on")
    a.sync()
    c.sync()
    check(second(c, U1) is not None and c.transcript(demo(c), S1).exists(), "silinmiş oturum başka hesaba eklenince kaydı da konuşması da inmeli")
    print("E5 bir hesapta silinip başka hesaba eklenen oturumun konuşması iner: tamam")


def new_mac(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1)
    a.sync()
    b.sync()
    a.assign(S1, ACCOUNT, "off")
    a.sync()
    b.sync()
    d = Mac(base, "MacD", "macd", "Mac-D")
    d.sync()
    check(not d.transcript(demo(d), S1).exists(), "her hesaptan çıkarılmış oturumun konuşması yeni Mac'e inmemeli")
    b.second().mkdir(parents=True, exist_ok=True)
    b.assign(S1, ACCOUNT2, "on")
    b.append(b.transcript(demo(b), S1), lines("uzadi", 2, day=4))
    b.sync()
    d.sync()
    check(second(d, U1) is not None and d.transcript(demo(d), S1).read_bytes() == b.transcript(demo(b), S1).read_bytes(),
          "uyuyan oturum başka hesaba eklenince aynı eşitlemede konuşması inmeli")
    print("E6 yeni Mac çıkarılmış oturumları indirmez, geri eklenince indirir: tamam")


def case_variant(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1)
    a.sync()
    b.sync()
    a.assign(S1, ACCOUNT, "off")
    a.sync()
    b.sync()
    b.assign(S1, ACCOUNT, "on")
    b.sync()
    report = a.sync(remote=f"file://{base}/Remote.git")
    check(report["recordsRestored"] == 1 and report["removalsSent"] == 0 and (a.records / f"local_{U1}.json").exists(),
          f"aynı repoya farklı harfle bağlanınca durum korunmalı: {report['recordsRestored']} {report['removalsSent']}")
    print("E7 aynı repo farklı harfle yazılınca durum korunur: tamam")


def addresses(base):
    base.mkdir(parents=True)
    a = Mac(base, "MacA", "maca", "Mac-A")
    cases = [
        ("https://github.com/Sahip/Depo/tree/main", "Sahip/Depo"),
        ("git@github.com:sahip/depo.git", "sahip/depo"),
        ("ssh://git@ssh.github.com:443/sahip/depo.git", "sahip/depo"),
        ("sahip/depo/", "sahip/depo"),
        ("github.com/sahip/depo", "sahip/depo"),
    ]
    for given, expected in cases:
        done = run(a, "set-remote", given)
        saved = json.loads((a.state / "settings.json").read_text())["remote"]
        check(done.returncode == 0 and saved == expected, f"{given} -> {saved}")
    for given in ("https://github.com/sahip", "https://gist.github.com/sahip/depo", "proje", "sahip/depo/fazla"):
        done = run(a, "set-remote", given)
        check(done.returncode != 0, f"{given} kabul edilmemeli")
    print("E8 adres biçimleri: tamam")


def commit_file(base, path, text, message="duzenle"):
    work = base / "elle"
    shutil.rmtree(work, ignore_errors=True)
    identity = ["-c", "user.name=Deneme", "-c", "user.email=deneme@ornek.invalid"]
    subprocess.run(["git", "clone", "-q", str(base / "remote.git"), str(work)], check=True)
    (work / path).write_text(text)
    subprocess.run(["git", "-C", str(work), *identity, "commit", "-q", "-am", message], check=True)
    subprocess.run(["git", "-C", str(work), "push", "-q", "origin", "main"], check=True)
    shutil.rmtree(work)


def recreated_other_first(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1)
    a.sync()
    b.sync()
    a.assign(S1, ACCOUNT, "off")
    check(a.sync()["removalsSent"] == 1, "çıkarma işareti gitmeli")
    shutil.rmtree(base / "remote.git")
    remote(base)
    b.sync()
    report = a.sync()
    check(report["recordsRestored"] == 0 and report["removalsSent"] == 1 and not (a.records / f"local_{U1}.json").exists(),
          f"yeniden açılan repoya öbür Mac önce eşitlese de çıkarılan oturum geri gelmemeli: {report['recordsRestored']} {report['removalsSent']}")
    check(b.sync()["recordsRemoved"] == 1 and not (b.records / f"local_{U1}.json").exists(), "çıkarma öbür Mac'e de gitmeli")
    print("E9 aynı adla yeniden açılan repoya öbür Mac önce eşitlese de çıkarma korunur: tamam")


def lost_index(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1)
    a.sync()
    b.sync()
    a.assign(S1, ACCOUNT, "off")
    a.sync()
    b.sync()
    b.assign(S1, ACCOUNT, "on")
    b.sync()
    for index in a.state.glob("index*.json"):
        index.write_text("bozuk")
    report = a.sync()
    check(report["recordsRestored"] == 1 and report["removalsSent"] == 0 and (a.records / f"local_{U1}.json").exists(),
          f"dizin bozulunca öbür Mac'in geri getirmesi geri alınmamalı: {report['recordsRestored']} {report['removalsSent']}")
    alias = base / "takma.git"
    alias.symlink_to(base / "remote.git")
    a.assign(S1, ACCOUNT, "off")
    a.sync()
    b.sync()
    b.assign(S1, ACCOUNT, "on")
    b.sync()
    report = a.sync(remote=f"file://{alias}")
    check(report["recordsRestored"] == 1 and report["removalsSent"] == 0, f"aynı repoya başka yoldan bağlanınca da geri getirme korunmalı: {report['recordsRestored']} {report['removalsSent']}")
    print("E10 dizin kaybolunca ya da repo başka yoldan bağlanınca çıkarma işaretleri korunur: tamam")


def branches(base):
    base.mkdir(parents=True)
    remote(base)
    work = base / "kod"
    identity = ["-c", "user.name=Deneme", "-c", "user.email=deneme@ornek.invalid"]
    subprocess.run(["git", "init", "-q", "-b", "master", str(work)], check=True)
    (work / "README.md").write_text("# Not\n")
    subprocess.run(["git", "-C", str(work), *identity, "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(work), *identity, "commit", "-q", "-m", "ilk"], check=True)
    subprocess.run(["git", "-C", str(work), "push", "-q", str(base / "remote.git"), "master"], check=True)
    a = Mac(base, "MacA", "maca", "Mac-A")
    start(a, S1, U1)
    done = run(a, "sync", "--json")
    check(done.returncode != 0 and "'main' dalı yok" in done.stdout + done.stderr and tree_of(base, "master") == ["README.md"],
          f"main dalı olmayan repoya yazılmamalı: {done.returncode} {done.stdout[-200:]}{done.stderr[-200:]}")
    other = base / "ikinci"
    b, = fresh(other, "MacB")
    start(b, S1, U1)
    b.sync()
    before = tree_of(other, "main")
    subprocess.run(["git", "-C", str(other / "remote.git"), "branch", "-m", "main", "trunk"], check=True)
    subprocess.run(["git", "-C", str(other / "remote.git"), "symbolic-ref", "HEAD", "refs/heads/trunk"], check=True)
    done = run(b, "sync", "--json")
    check(done.returncode != 0 and "'main' dalı yok" in done.stdout + done.stderr and tree_of(other, "trunk") == before,
          "dalı yeniden adlandırılan repoya her şey baştan yüklenmemeli")
    print("E11 main dalı olmayan ya da dalı değişen repo reddedilir: tamam")


def tree_of(base, branch):
    out = subprocess.run(["git", "-C", str(base / "remote.git"), "ls-tree", "-r", "--name-only", branch], capture_output=True, text=True)
    return out.stdout.splitlines()


def readme_only(base):
    base.mkdir(parents=True)
    remote(base)
    work = base / "kod"
    identity = ["-c", "user.name=Deneme", "-c", "user.email=deneme@ornek.invalid"]
    subprocess.run(["git", "init", "-q", "-b", "main", str(work)], check=True)
    (work / "README.md").write_text("# Notum\n")
    subprocess.run(["git", "-C", str(work), *identity, "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(work), *identity, "commit", "-q", "-m", "ilk"], check=True)
    subprocess.run(["git", "-C", str(work), "push", "-q", str(base / "remote.git"), "main"], check=True)
    a = Mac(base, "MacA", "maca", "Mac-A")
    start(a, S1, U1)
    check(a.sync()["uploadedFiles"] >= 1, "yalnız README'li repoya şablon kurmadan da eşitlenebilmeli")
    text = blob(base, "README.md").decode()
    check("# Notum" in text and "Bu depoyu Claude Git Sync yazar" in text and ".claude-git-sync" in tree(base), "ilk eşitleme README'ye işareti ve kimlik dosyasını eklemeli")
    a.write(a.transcript(demo(a), S1), lines("uzadi", 6))
    check(a.sync()["uploadedFiles"] >= 1, "ikinci eşitleme de çalışmalı, repo yabancı sayılmamalı")
    commit_file(base, "README.md", "# Notum\n", "isareti sil")
    report = a.sync()
    check("Bu depoyu Claude Git Sync yazar" in blob(base, "README.md").decode() and report["problems"] == [], "README'den silinen işaret yeniden eklenmeli")
    print("E12 yalnız README'li ya da işareti silinmiş repo eşitlenmeye devam eder: tamam")


def rewritten(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Uzun")
    a.sync()
    b.sync()
    original = a.transcript(demo(a), S1).read_bytes()
    changed = original.replace(b"bas-1", b"BAS-1", 1) + lines("ek", 2, day=2)
    a.write(a.transcript(demo(a), S1), changed)
    report = a.sync()
    forks = report["forks"]
    check(len(forks) == 1 and report["conflicts"] == [], f"ortasından değişen döküm çatal olmalı: {forks} {report['conflicts']}")
    main_path = f"projects/_home-Projects-demo/{S1}.jsonl"
    fork_path = f"projects/_home-Projects-demo/{forks[0]['fork']}.jsonl"
    check(content(base, main_path) == changed and content(base, fork_path) == original, "GitHub'da yeni hâl de eski hâl de durmalı")
    b.sync()
    check(b.transcript(demo(b), S1).read_bytes() == changed and b.transcript(demo(b), forks[0]["fork"]).read_bytes() == original, "öbür Mac'te iki hâl de olmalı")
    check(len(b.fork_records(U1)) == 1, "eski hâl öbür Mac'te ayrı oturum olarak görünmeli")
    quiet(a, b)
    print("E13 ortasından değişen döküm GitHub'daki eski hâli silmez, çatal olur: tamam")


def conversation_accounts(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Sohbet", lastActivityAt=1000)
    both_accounts(a, b)
    a.write(a.transcript(demo(a), S2), lines("temiz", 3, day=2))
    a.rewrite(U1, cliSessionId=S2, priorCliSessionIds=[S1], priorCliSessionLeftAt={S1: 2000}, lastActivityAt=3000)
    report = a.sync()
    check(second(a, U1)["cliSessionId"] == S2 and second(a, U1)["priorCliSessionIds"] == [S1] and report["recordsShared"] >= 1,
          f"bir hesaptaki /clear öteki hesaptaki kopyaya da geçmeli: {second(a, U1)}")
    b.sync()
    check(b.read_record(U1)["cliSessionId"] == S2 and second(b, U1)["cliSessionId"] == S2 and b.transcript(demo(b), S2).exists(),
          "/clear öbür Mac'te iki hesaba da gelmeli")
    b.write(b.transcript(demo(b), S3), lines("hesap1", 2, day=3))
    b.rewrite(U1, cliSessionId=S3, priorCliSessionIds=[S1, S2], priorCliSessionLeftAt={S1: 2000, S2: 4000}, lastActivityAt=5000,
              bridgeSessionIds=["k1"], isStarred=True, remoteControlSpawn={"x": 1})
    b.write(b.transcript(demo(b), S4), lines("hesap2", 2, day=4))
    data = second(b, U1)
    data.update(cliSessionId=S4, priorCliSessionIds=[S1, S2], priorCliSessionLeftAt={S1: 2000, S2: 4500}, lastActivityAt=6000)
    put(b, U1, data)
    report = b.sync()
    forks = b.fork_records(U1)
    check(report["recordsForked"] == 1 and len(forks) == 1 and forks[0]["cliSessionId"] == S3,
          f"iki hesapta ayrı /clear yapılınca önce bırakılan konuşma çatal olmalı: {report['recordsForked']} {forks}")
    check(all(key not in forks[0] for key in ("priorCliSessionIds", "priorCliSessionLeftAt", "bridgeSessionIds", "isStarred", "remoteControlSpawn")),
          f"çatal önceki dökümleri ve hesaba bağlı alanları taşımamalı: {sorted(forks[0])}")
    check(b.read_record(U1)["cliSessionId"] == S4 and second(b, U1)["cliSessionId"] == S4, "iki hesap da sonra devam edilen konuşmaya geçmeli")
    check(len(report["forks"]) == 1 and "Mac-B çatalı" in report["forks"][0]["name"], f"çatal notu bir kez ve doğru adla olmalı: {report['forks']}")
    a.sync()
    check(a.read_record(U1)["cliSessionId"] == S4 and second(a, U1)["cliSessionId"] == S4 and [f["cliSessionId"] for f in a.fork_records(U1)] == [S3],
          "öbür Mac'te de aynı sonuç olmalı")
    rows = a.rows()
    check(S3 in rows and S4 in rows, f"çatal tabloda ayrı satır olmalı: {sorted(rows)}")
    a.assign(S4, ACCOUNT, "off")
    check(not (a.records / f"local_{U1}.json").exists() and [f["cliSessionId"] for f in a.fork_records(U1)] == [S3],
          "asıl oturum çıkarılınca çatal yerinde kalmalı")
    a.assign(S4, ACCOUNT, "on")
    quiet(a, b)
    print("E14 /clear hesaplar arasında ortak, iki hesapta ayrışan konuşma çatal olur: tamam")


def held_twice(base):
    a, = fresh(base, "MacA")
    family(a)
    both_accounts(a)
    check(second(a, U2) is not None and second(a, U2)["displayParentSessionId"] == f"local_{U3}", "alt oturum öteki hesapta da olmalı")
    a.config(ACCOUNT)
    data = second(a, U2)
    data["displayParentSessionId"] = f"local_{U1}"
    put(a, U2, data)
    first = a.sync(claude="open")
    check(first["recordsWaiting"] >= 1 and a.read_record(U2)["displayParentSessionId"] == f"local_{U3}", f"Claude açıkken o hesaba yazılmamalı: {first['recordsWaiting']}")
    again = a.sync(claude="open")
    check(second(a, U2)["displayParentSessionId"] == f"local_{U1}" and again["recordsSent"] == 0 and again["recordsWaiting"] >= 1,
          f"Claude açık kaldıkça taşıma geri alınmamalı: {second(a, U2).get('displayParentSessionId')} {again['recordsSent']}")
    a.config(None)
    a.sync()
    check(a.read_record(U2)["displayParentSessionId"] == f"local_{U1}" and second(a, U2)["displayParentSessionId"] == f"local_{U1}",
          "Claude kapanınca taşıma öteki hesaba da işlenmeli")
    quiet(a)
    print("E15 Claude öteki hesapla açıkken yapılan taşıma birkaç eşitleme sonra da korunur: tamam")


def restored_copy(base):
    a, b = fresh(base, "MacA", "MacB")
    family(a)
    both_accounts(a, b)
    a.assign(S2, ACCOUNT, "off")
    a.sync()
    b.sync()
    check(not (b.records / f"local_{U2}.json").exists(), "çıkarma öbür Mac'e gitmeli")
    data = second(b, U2)
    data.update(displayParentSessionId=f"local_{U1}", isArchived=True, archiveSetAtMs=6000, title="Yeni alt", titleSource="user", titleSetAtMs=6000)
    put(b, U2, data)
    b.sync()
    a.sync()
    check(second(a, U2)["displayParentSessionId"] == f"local_{U1}" and second(a, U2)["title"] == "Yeni alt", "değişiklik öbür Mac'in öteki hesabına gelmeli")
    a.assign(S2, ACCOUNT, "on")
    a.sync()
    for mac in (a, b):
        if mac is b:
            b.sync()
        for got in (mac.read_record(U2), second(mac, U2)):
            check(got["displayParentSessionId"] == f"local_{U1}" and got["isArchived"] is True and got["archiveSetAtMs"] == 6000 and got["title"] == "Yeni alt",
                  f"geri getirilen eski kopya yeni değerleri almalı, öteki hesap geri alınmamalı: {mac.host} {got}")
    quiet(a, b)
    print("E16 geri getirilen eski kopya sonradan yapılan taşıma, ad ve arşivi geri almaz: tamam")


def lost_base(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Eski ad", titleSource="user", titleSetAtMs=1000)
    a.sync()
    b.sync()
    a.rewrite(U1, title="Yeni ad", titleSetAtMs=5000)
    a.sync()
    for index in b.state.glob("index*.json"):
        index.write_text("bozuk")
    record_path = f"desktop/{ACCOUNT}/{ORGANIZATION}/local_{U1}.json"
    b.sync()
    check(b.read_record(U1)["title"] == "Yeni ad" and json.loads(content(base, record_path))["title"] == "Yeni ad", "dizin kaybolunca yeni ad gelmeli, GitHub'daki ezilmemeli")
    b.sync()
    a.sync()
    check(json.loads(content(base, record_path))["title"] == "Yeni ad" and a.read_record(U1)["title"] == "Yeni ad", "sonraki eşitlemelerde de eski ad geri gelmemeli")
    quiet(a, b)
    print("E17 dizin kaybolan Mac'teki eski kayıt yenisini ezmez: tamam")


def archive_group(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1)
    both_accounts(a, b)
    a.rewrite(U1, autoArchiveExempt=True)
    a.sync()
    check(second(a, U1).get("autoArchiveExempt") is True, "arşiv muafiyeti öteki hesaba geçmeli")
    b.sync()
    check(b.read_record(U1).get("autoArchiveExempt") is True and second(b, U1).get("autoArchiveExempt") is True, "muafiyet öbür Mac'te iki hesaba da gelmeli")
    a.rewrite(U1, isArchived=True, archiveSetAtMs=8000)
    data = second(b, U1)
    data.update(isArchived=True, archiveSetAtMs=8500, autoArchiveExempt=False)
    put(b, U1, data)
    a.sync()
    b.sync()
    a.sync()
    for mac in (a, b):
        for got in (mac.read_record(U1), second(mac, U1)):
            check(got["isArchived"] is True and got["archiveSetAtMs"] == 8500 and got.get("autoArchiveExempt") is False,
                  f"arşiv alanları birlikte gitmeli, sonra yapılan kazanmalı: {mac.host} {got}")
    data = second(a, U1)
    data.update(isArchived=False, archiveSetAtMs=9000)
    put(a, U1, data)
    a.sync()
    b.sync()
    for mac in (a, b):
        for got in (mac.read_record(U1), second(mac, U1)):
            check(got["isArchived"] is False and got["archiveSetAtMs"] == 9000, f"arşivden çıkarma zamanıyla her yere gitmeli: {mac.host} {got}")
    quiet(a, b)
    print("E18 arşiv alanları birlikte eşitlenir, gidip gelmez: tamam")


def two_organizations(base):
    a, = fresh(base, "MacA")
    start(a, S1, U1)
    other = a.records.parent / ORGANIZATION3
    a.write(other / f"local_{U1}.json", (a.records / f"local_{U1}.json").read_bytes())
    a.sync()
    a.assign(S1, ACCOUNT, "off")
    check(not (a.records / f"local_{U1}.json").exists() and not (other / f"local_{U1}.json").exists(), "aynı hesabın iki kurumundaki kopya da çıkarılmalı")
    a.assign(S1, ACCOUNT, "on")
    check((a.records / f"local_{U1}.json").exists() and (other / f"local_{U1}.json").exists(), "geri getirilince iki kopya da gelmeli")
    a.sync()
    a.rewrite(U1, title="Yeni", titleSource="user", titleSetAtMs=5000)
    a.sync()
    check(json.loads((other / f"local_{U1}.json").read_text())["title"] == "Yeni", "aynı hesabın öteki kurumundaki kopya da adı almalı")
    quiet(a)
    print("E19 aynı hesabın iki kurumundaki kopya birlikte çıkar, birlikte gelir: tamam")


def later_wins(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="İlk")
    both_accounts(a, b)
    a.rewrite(U1, title="Kuzey", titleSource="user", titleSetAtMs=5000)
    data = second(b, U1)
    data.update(title="Batı", titleSource="user", titleSetAtMs=6000)
    put(b, U1, data)
    a.sync()
    b.sync()
    a.sync()
    for mac in (a, b):
        for got in (mac.read_record(U1), second(mac, U1)):
            check((got["title"], got["titleSource"], got["titleSetAtMs"]) == ("Batı", "user", 6000), f"sonra verilen ad her yerde kalmalı: {mac.host} {got}")
    b.rewrite(U1, title="Doğu", titleSetAtMs=9000)
    data = second(a, U1)
    data.update(title="Güney", titleSetAtMs=8000)
    put(a, U1, data)
    b.sync()
    a.sync()
    b.sync()
    for mac in (a, b):
        for got in (mac.read_record(U1), second(mac, U1)):
            check((got["title"], got["titleSetAtMs"]) == ("Doğu", 9000), f"önce eşitlense de sonra verilen ad kazanmalı: {mac.host} {got}")
    a.rewrite(U1, title="Zeta", titleSetAtMs=10000)
    data = second(a, U1)
    data.update(title="Alfa", titleSetAtMs=11000)
    put(a, U1, data)
    a.sync()
    b.sync()
    for mac in (a, b):
        for got in (mac.read_record(U1), second(mac, U1)):
            check((got["title"], got["titleSetAtMs"]) == ("Alfa", 11000), f"aynı Mac'te iki hesapta verilen adlardan sonraki kalmalı: {mac.host} {got}")
    quiet(a, b)
    print("E20 iki Mac'te, iki hesapta verilen adlardan sonra verilen kazanır: tamam")


def kept_on_cleared(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Sohbet", lastActivityAt=1000)
    a.sync()
    b.sync()
    b.write(b.transcript(demo(b), S2), lines("yeni", 3, day=5))
    b.rewrite(U1, cliSessionId=S2, priorCliSessionIds=[S1], priorCliSessionLeftAt={S1: 2000}, lastActivityAt=6000)
    b.sync()
    a.append(a.transcript(demo(a), S1), lines("devam", 2, day=3))
    a.rewrite(U1, lastActivityAt=3500, completedTurns=2)
    report = a.sync()
    forks = a.fork_records(U1)
    check(report["recordsForked"] == 1 and len(forks) == 1 and forks[0]["cliSessionId"] not in (S1, S2),
          f"/clear'dan sonra eski dökümde devam edilen konuşma kendi dökümüyle çatal olmalı: {report['recordsForked']} {forks}")
    copy = forks[0]["cliSessionId"]
    here = a.transcript(demo(a), S1).read_bytes()
    check(a.transcript(demo(a), copy).read_bytes() == here and content(base, f"projects/_home-Projects-demo/{copy}.jsonl") == here,
          "çatalın dökümü buradaki devamı taşımalı ve aynı eşitlemede GitHub'a gitmeli")
    check(a.read_record(U1)["cliSessionId"] == S2, "asıl kayıt sonra devam edilen konuşmaya geçmeli")
    rows = a.rows()
    check(S2 in rows and copy in rows, f"çatal ayrı satır olmalı, ortak eski döküm iki satırı birleştirmemeli: {sorted(rows)}")
    b.sync()
    check([f["cliSessionId"] for f in b.fork_records(U1)] == [copy] and b.transcript(demo(b), copy).read_bytes() == here, "öbür Mac'te de çatal olmalı")
    quiet(a, b)
    print("E21 /clear'dan sonra eski dökümde devam edilen konuşma kendi dökümüyle çatal olur: tamam")


def unrelated(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Sohbet", lastActivityAt=1000)
    both_accounts(a, b)
    a.write(a.transcript(demo(a), S2), lines("tasindi", 3, day=2))
    a.rewrite(U1, cliSessionId=S2, lastActivityAt=2000)
    report = a.sync()
    check(second(a, U1)["cliSessionId"] == S2 and report["recordsForked"] == 0, f"bir hesapta bağsız yeni konuşmaya geçilince öteki hesap çatalsız izlemeli: {report['recordsForked']}")
    report = b.sync()
    check(b.read_record(U1)["cliSessionId"] == S2 and second(b, U1)["cliSessionId"] == S2 and report["recordsForked"] == 0,
          f"yalnız bir yerde değişen konuşmaya öbür Mac'te çatalsız geçilmeli: {report['recordsForked']}")
    a.append(a.transcript(demo(a), S2), lines("a-devam", 2, day=3))
    a.rewrite(U1, lastActivityAt=3000)
    b.write(b.transcript(demo(b), S3), lines("b-yeni", 2, day=4))
    b.rewrite(U1, cliSessionId=S3, lastActivityAt=4000)
    a.sync()
    report = b.sync()
    check(report["recordsForked"] >= 1 and [f["cliSessionId"] for f in b.fork_records(U1)] == [S2] and b.read_record(U1)["cliSessionId"] == S3
          and second(b, U1)["cliSessionId"] == S3, f"iki yerde de değişen bağsız konuşmalar çatal olmalı, hiçbiri kaybolmamalı: {report['recordsForked']} {b.fork_records(U1)}")
    a.sync()
    check(a.read_record(U1)["cliSessionId"] == S3 and [f["cliSessionId"] for f in a.fork_records(U1)] == [S2]
          and a.transcript(demo(a), S2).read_bytes() == b.transcript(demo(b), S2).read_bytes(), "öbür Mac'te de iki konuşma olmalı")
    quiet(a, b)
    print("E22 bağsız iki konuşma: yalnız biri değiştiyse ona geçilir, ikisi de değiştiyse çatal olur: tamam")


def fields_with_progress(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Sohbet", lastActivityAt=1000)
    a.sync()
    b.sync()
    a.rewrite(U1, model="m2", permissionMode="plan")
    b.append(b.transcript(demo(b), S1), lines("devam", 2, day=3))
    b.rewrite(U1, lastActivityAt=5000, completedTurns=3)
    a.sync()
    b.sync()
    a.sync()
    for mac in (a, b):
        got = mac.read_record(U1)
        check((got["model"], got["permissionMode"], got["lastActivityAt"], got["completedTurns"]) == ("m2", "plan", 5000, 3),
              f"konuşmada geride kalan Mac'in öteki alan değişiklikleri de kalmalı: {mac.host} {got}")
    quiet(a, b)
    print("E23 konuşmada öndeki Mac öteki Mac'in model ve izin değişikliğini silmez: tamam")


def state_files(mac):
    return {str(p.relative_to(mac.state)): p.read_bytes() for p in sorted(mac.state.rglob("*")) if p.is_file()}


def look(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1)
    a.sync()
    before = state_files(b)
    done = run(b, "look")
    check(done.returncode == 1 and "inmemiş değişiklik var" in done.stdout, f"hiç eşitlememiş Mac GitHub'da değişiklik görmeli: {done.returncode} {done.stdout}{done.stderr}")
    check(state_files(b) == before, "bakmak bu Mac'te hiçbir şey yazmamalı")
    b.sync()
    done = run(b, "look")
    check(done.returncode == 0 and "aynı" in done.stdout, f"eşitlemeden sonra GitHub'la aynı görünmeli: {done.returncode} {done.stdout}{done.stderr}")
    a.append(a.transcript(demo(a), S1), lines("yeni", 2, day=2))
    a.sync()
    remote_before = tree(base)
    before = state_files(b)
    done = run(b, "look")
    check(done.returncode == 1 and "inmemiş değişiklik var" in done.stdout, f"öbür Mac gönderince yeni değişiklik görülmeli: {done.returncode} {done.stdout}")
    check(state_files(b) == before and tree(base) == remote_before, "bakmak ne bu Mac'e ne GitHub'a bir şey yazmalı")
    check(run(a, "look").returncode == 0, "gönderen Mac GitHub'la aynı görmeli")
    command = [str(BINARY), "--cli", "look", "--root", str(b.root), "--home", b.home, "--remote", f"file://{base}/yok.git", "--host", b.host]
    done = subprocess.run(command, capture_output=True, text=True)
    check(done.returncode == 2 and "bakılamadı" in done.stdout, f"ulaşılamayan repoda bakılamadı denmeli: {done.returncode} {done.stdout}")
    print("E24 GitHub'a yalnız bakmak: değişikliği görür, hiçbir şey yazmaz: tamam")


def old_report(base):
    a, = fresh(base, "MacA")
    start(a, S1, U1)
    a.sync()
    reports = list(a.state.glob("last-report*.json"))
    check(len(reports) == 1 and run(a, "last").returncode == 0, f"eşitlemeden sonra son rapor okunmalı: {reports}")
    data = json.loads(reports[0].read_text())
    for key in ("recordsPending", "recordsAppeared", "recordsShared"):
        data.pop(key, None)
    reports[0].write_text(json.dumps(data))
    done = run(a, "last")
    check(done.returncode == 0 and "Son eşitleme" in done.stdout, f"eski sürümün yazdığı, yeni alanları olmayan rapor da okunmalı: {done.returncode} {done.stdout}")
    print("E25 eski sürümün yazdığı son rapor yeni sürümde okunur: tamam")


def stopped(base):
    a, b = fresh(base, "MacA", "MacB")
    for n in range(30):
        session = f"cccccccc-0000-4000-8000-0000000003{n:02d}"
        a.write(a.transcript(demo(a), session), lines(f"d{n}", 80))
        a.record(f"dddddddd-0000-4000-8000-0000000003{n:02d}", cliSessionId=session, cwd=a.home + "/Projects/demo", title=f"D{n}", lastActivityAt=100, completedTurns=1)
    a.sync()
    present, done = 0, None
    for delay in (0.6, 0.9, 1.2, 1.6, 2.0, 2.6, 3.2):
        command = [str(BINARY), "--cli", "sync", "--json", "--root", str(b.root), "--home", b.home, "--remote", b.remote, "--host", b.host,
                   "--part-size", "1000", "--batch-bytes", "4000", "--claude", "closed", "--stop-after", str(delay)]
        done = subprocess.run(command, capture_output=True, text=True)
        present = len(list(b.projects.rglob("*.jsonl")))
        log = "\n".join(p.read_text() for p in sorted((b.state / "logs").glob("*.log")))
        if present > 0 and "indirme partisi" in log:
            break
    check(done.returncode != 0 and "durduruldu" in (done.stdout + done.stderr), f"durdurulan eşitleme durduruldu demeli: {done.returncode} {done.stdout[-200:]}{done.stderr[-200:]}")
    check(0 < present < 30, f"durdurma indirmenin ortasında olmalı: {present}/30")
    check("indirme partisi" in log and "eşitleme durduruldu" in log, "günlük partileri ve durdurmayı yazmalı")
    report = b.sync()
    check(report["downloadedFiles"] <= 30 - present + 1, f"yeniden eşitleme yalnız kalanları indirmeli: {report['downloadedFiles']} / {30 - present}")
    check(all(b.transcript(demo(b), p.name[:-6]).read_bytes() == p.read_bytes() for p in a.projects.rglob("*.jsonl")), "sonunda hepsi aynı olmalı")
    print("E26 durdurulan eşitleme o ana kadar ineni saklar, yeniden eşitleme kalanı indirir: tamam")


def flaky_push(base):
    a, = fresh(base, "MacA")
    start(a, S1, U1)
    hook = base / "remote.git" / "hooks" / "pre-receive"
    marker = base / "bir-kez-kesildi"
    hook.write_text(f"#!/bin/sh\nif [ ! -e '{marker}' ]; then touch '{marker}'; echo 'error: RPC failed; curl 55 Send failure: Broken pipe' >&2; exit 1; fi\nexit 0\n")
    hook.chmod(0o755)
    report = a.sync()
    log = "\n".join(p.read_text() for p in sorted((a.state / "logs").glob("*.log")))
    check(report["pushes"] >= 1 and report["uploadedFiles"] >= 1 and "yeniden denenecek" in log, f"yarıda kesilen gönderim kendiliğinden yeniden denenmeli: {report['pushes']} {report['problems']}")
    print("E27 yarıda kesilen gönderim kendiliğinden yeniden denenir: tamam")


def aliased(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Kısayol")
    a.write(a.projects / demo(a) / S1 / "subagents" / "agent-a1.jsonl", lines("alt", 5))
    a.sync()
    real = b.projects / (a.key + "-Projects-demo")
    for source in (a.projects / demo(a)).rglob("*"):
        if source.is_file():
            b.write(real / source.relative_to(a.projects / demo(a)), source.read_bytes())
    (b.projects / demo(b)).symlink_to(real, target_is_directory=True)
    b.record(U1, cliSessionId=S1, cwd=b.home + "/Projects/demo", title="Kısayol", titleSource="auto", lastActivityAt=100, completedTurns=1)
    report = b.sync()
    raw = [name for name in tree(base) if name.startswith(f"projects/{a.key}")]
    check(report["problems"] == [] and report["downloadedFiles"] == 0 and report["uploadedFiles"] == 0 and raw == [],
          f"kısayolla açılan aynı klasör yeniden inmemeli, başka adla gitmemeli: inen {report['downloadedFiles']} giden {report['uploadedFiles']} ham {raw[:3]} sorun {report['problems'][:2]}")
    b.append(real / f"{S1}.jsonl", lines("b-devam", 2, day=2))
    report = b.sync()
    check(report["uploadedFiles"] == 1 and not [n for n in tree(base) if n.startswith(f"projects/{a.key}")], f"kısayol klasörde devam ev klasörü adıyla gitmeli: {report['uploadedFiles']}")
    a.sync()
    check(a.transcript(demo(a), S1).read_bytes() == (real / f"{S1}.jsonl").read_bytes(), "devam öbür Mac'e inmeli")
    query = base / "sorgu.json"
    query.write_text('[{"sort":"size"}]')
    sizes = [row.get("size") for row in json.loads(b.cli("table", str(query)))["all"]]
    whole = sum(path.stat().st_size for path in real.rglob("*") if path.is_file())
    check(sizes == [whole], f"kısayol klasördeki dosyalar boyuta iki kez eklenmemeli: {sizes}, beklenen {whole}")
    quiet(a, b)
    print("E28 kısayolla açılan proje klasörü ev klasörü adıyla eşlenir; yeniden inmez, başka adla gitmez: tamam")


def claude_files(mac):
    files = {}
    for root in (mac.projects, mac.records.parents[1]):
        for p in sorted(root.rglob("*")):
            if p.is_file():
                files[str(p)] = p.read_bytes()
    for p in sorted(mac.state.glob("*.json")):
        files[str(p)] = p.read_bytes()
    return files


def preview(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Ortak", completedTurns=3)
    a.sync()
    b.sync()
    b.append(b.transcript(demo(b), S1), lines("b-devam", 3, day=2))
    b.rewrite(U1, lastActivityAt=500, completedTurns=5)
    start(b, S2, U2, title="B'nin yenisi", completedTurns=2, lastActivityAt=600)
    b.sync()
    start(a, S3, U3, title="A'nın yenisi", completedTurns=1, lastActivityAt=700)
    before = claude_files(a)
    done = run(a, "preview")
    rows = {line.split("\t")[0]: line.split("\t")[1:] for line in done.stdout.strip().splitlines()}
    check(done.returncode == 0, f"önizleme çalışmalı: {done.stderr[-300:]}")
    check("inecek" in rows.get(S1, [""])[0] and rows[S1][1] == "mesaj 3/5", f"GitHub'da ilerideki oturum inecek görünmeli, mesaj farkıyla: {rows.get(S1)}")
    check("yalnız-github" in rows.get(S2, [""])[0] and f"gelecek-kayıt" in rows and any(U2 in p for p in [l for l in done.stdout.splitlines() if l.startswith("gelecek-kayıt")]),
          f"yalnız GitHub'daki oturum gelecek görünmeli: {rows.get(S2)}")
    check("yalnız-burada" in rows.get(S3, [""])[0] and "gidecek" in rows[S3][0], f"yalnız buradaki oturum gidecek görünmeli: {rows.get(S3)}")
    origins = [line.split("\t") for line in done.stdout.splitlines() if line.startswith("gelecek-köken")]
    check(any(U2 in item[1] and item[2] == "Mac-B" for item in origins), f"gelmemiş oturumun ilk açıldığı Mac önizlemede bilinmeli: {origins}")
    check(f"son-devam\t{S2}\tMac-B" in done.stdout, f"gelmemiş oturumun son devam ettiği Mac önizlemede bilinmeli: {done.stdout[-400:]}")
    check(claude_files(a) == before, "önizleme Claude verisine ve uygulamanın dizinine hiçbir şey yazmamalı")
    a.sync()
    done = run(a, "preview")
    check(done.stdout.strip() == "", f"eşitlemeden sonra önizleme boş olmalı: {done.stdout[:300]}")
    print("E29 önizleme: ileride, geride, yalnız bir yerde olan oturumları gösterir, hiçbir şey yazmaz: tamam")


def linked(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Taşınan")
    start(a, S2, U2, title="Kopuk")
    a.sync()
    moved = b.root / "Projects" / "demo" / ".claude" / "sessions" / demo(b)
    moved.mkdir(parents=True)
    (moved / f"{S1}.jsonl").write_bytes(a.transcript(demo(a), S1).read_bytes())
    folder = b.projects / demo(b)
    folder.mkdir(parents=True)
    (folder / f"{S1}.jsonl").symlink_to(moved / f"{S1}.jsonl")
    (folder / f"{S2}.jsonl").symlink_to(moved / f"{S2}.jsonl")
    (b.root / "gizli.txt").write_text("GIZLI")
    (folder / f"{S3}.jsonl").symlink_to(b.root / "gizli.txt")
    report = b.sync(expect=None)
    log = "\n".join(p.read_text() for p in sorted((b.state / "logs").glob("*.log")))
    check((folder / f"{S1}.jsonl").is_symlink() and (folder / f"{S2}.jsonl").is_symlink(), "kısayollar kısayol olarak kalmalı")
    check((moved / f"{S2}.jsonl").read_bytes() == a.transcript(demo(a), S2).read_bytes(), "kopuk kısayolun gösterdiği yere döküm yazılmalı")
    check(not any("GIZLI" in blob(base, n).decode(errors="replace") for n in tree(base) if n.startswith("projects/") and S3 in n),
          "başka dosyayı gösteren kısayol izlenmemeli, içeriği gitmemeli")
    check(not [p for p in report["problems"] if S1 in p or S2 in p], f"izlenen ve kopuk kısayolda sorun çıkmamalı: {report['problems']}")
    check("kısayol izlendi" in log and S3 in log, "günlük izlenen ve izlenmeyen kısayolları yazmalı")
    (moved / f"{S1}.jsonl").open("ab").write(lines("b-devam", 2, day=2))
    report = b.sync(expect=None)
    check(report["uploadedFiles"] >= 1 and content(base, f"projects/_home-Projects-demo/{S1}.jsonl") == (moved / f"{S1}.jsonl").read_bytes(),
          "kısayolun gösterdiği dökümdeki devam gitmeli")
    a.sync()
    a.append(a.transcript(demo(a), S1), lines("a-devam", 2, day=3))
    a.sync()
    b.sync(expect=None)
    check((folder / f"{S1}.jsonl").is_symlink() and (moved / f"{S1}.jsonl").read_bytes() == a.transcript(demo(a), S1).read_bytes(),
          "inen devam kısayolu bozmadan gerçek dosyaya yazılmalı")
    print("E30 kısayol dökümler: izlenir, kopuğunun hedefi yazılır, başka dosyayı gösteren izlenmez: tamam")


def missing_folders(base):
    a, b = fresh(base, "MacA", "MacB")
    for mac in (a, b):
        mac.home = str(base / "Users" / mac.root.name.lower())
        mac.key = "".join(c if c.isascii() and c.isalnum() else "-" for c in mac.home)
        Path(mac.home).mkdir(parents=True)
    home_a, home_b = Path(a.home), Path(b.home)
    (home_a / "Projects" / "demo").mkdir(parents=True)
    start(a, S1, U1, title="Klasörlü")
    outside = base / "ortak" / "is"
    outside.mkdir(parents=True)
    start(a, S2, U2, title="Ev dışında", cwd=str(outside))
    start(a, S4, U3, title="Klasörü burada hiç olmayan", cwd=a.home + "/Projects/silinen")
    start(a, S5, U4, title="Worktree, deposu B'de var", cwd=a.home + "/Projects/depo/.claude/worktrees/w1")
    start(a, S6, U5, title="Worktree, deposu B'de yok", cwd=a.home + "/Projects/yok/.claude/worktrees/w2")
    (home_b / "Projects" / "depo").mkdir(parents=True)
    terminal = a.projects / (a.key + "-Projects-uc") / f"{S3}.jsonl"
    terminal.parent.mkdir(parents=True)
    first = {"type": "user", "cwd": a.home + "/Projects/uc", "sessionId": S3, "timestamp": "2026-12-01T09:00:00.000Z", "message": {"role": "user", "content": "selam"}}
    terminal.write_bytes((json.dumps(first) + "\n").encode() + lines("uc", 2))
    a.sync()
    check(not (home_a / "Projects" / "uc").exists(), "kendi terminal oturumunun klasörü kendi Mac'inde açılmamalı")
    check(not (home_a / "Projects" / "silinen").exists(), "kendi oturumunun burada olmayan klasörü kendi Mac'inde açılmamalı")
    shutil.rmtree(outside)
    b.records.mkdir(parents=True, exist_ok=True)
    wanted = {b.home + "/Projects/demo", str(outside), b.home + "/Projects/silinen", b.home + "/Projects/yok/.claude/worktrees/w2"}
    look = [str(BINARY), "--cli", "preview", "--root", str(b.root), "--home", b.home, "--remote", b.remote, "--host", b.host, "--claude", "closed"]
    done = subprocess.run(look, capture_output=True, text=True)
    planned = {line.split("\t")[1] for line in done.stdout.splitlines() if line.startswith("açılacak-klasör\t")}
    check(done.returncode == 0 and wanted <= planned, f"önizleme açılacak klasörleri göstermeli: {planned} {done.stderr[-300:]}")
    check(not any(Path(p).exists() for p in wanted), "önizleme klasör açmamalı")
    report = b.sync(expect=None)
    made = wanted | {b.home + "/Projects/uc"}
    check(not report["problems"], f"sorun çıkmamalı: {report['problems']}")
    check(all(Path(p).is_dir() and not any(Path(p).iterdir()) for p in made), f"eksik klasörler boş açılmalı: {[p for p in made if not Path(p).is_dir()]}")
    check(report["foldersMade"] == len(made), f"açılan klasör sayısı {report['foldersMade']}, beklenen {len(made)}")
    record = json.loads((b.records / f"local_{U1}.json").read_text())
    check(record["cwd"] == b.home + "/Projects/demo", f"kayıttaki yolun kullanıcı adı kısmı çevrilmeli: {record['cwd']}")
    check(not (home_b / "Projects" / "depo" / ".claude").exists(), "deposu bu Mac'te olan worktree'nin klasörü deponun içine açılmamalı")
    a.sync()
    check(not (home_a / "Projects" / "silinen").exists() and not (home_a / "Projects" / "uc").exists(),
          "kendi oturumlarının silinen ya da hiç olmayan klasörü kendi Mac'inde açılmamalı")
    (home_b / "Projects" / "demo").rmdir()
    b.sync(expect=None)
    check(not (home_b / "Projects" / "demo").exists(), "bir kez açılıp silinen klasör yeniden açılmamalı")
    done = subprocess.run(look, capture_output=True, text=True)
    check(not [line for line in done.stdout.splitlines() if line.startswith("açılacak-klasör")], f"sonra açılacak klasör kalmamalı: {done.stdout[:300]}")
    log = "\n".join(p.read_text() for p in sorted((b.state / "logs").glob("*.log")))
    check(log.count("klasör açıldı") == len(made), "günlük açılan her klasörü yazmalı")
    check(log.count("klasör açılmadı") == 1 and "/Projects/depo/.claude/worktrees/w1" in log, "açılmayan worktree klasörü günlüğe bir kez yazılmalı")
    print("E31 eksik oturum klasörleri: başka Mac'ten gelenler boş açılır, kendi oturumunun ve bir kez açılıp silinenin klasörü açılmaz: tamam")


def unknown_origin(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Ortak")
    a.sync()
    b.sync()
    b.record(U4, cliSessionId=S4, cwd=b.home + "/Projects/demo", title="Dökümsüz", titleSource="auto", lastActivityAt=650)
    b.sync(expect=None)
    origin = [name for name in tree(base) if name.startswith(f"desktop/origins/local_{U4}.json/")]
    check(origin and json.loads(blob(base, origin[0])).get("host") == "Mac-B",
          f"dökümü olmayan oturumun kökeni, onu ilk eşitleyen Mac olarak bir kez yazılmalı: {origin}")
    work = base / "elle"
    subprocess.run(["git", "clone", "-q", str(base / "remote.git"), str(work)], check=True)
    subprocess.run(["git", "-C", str(work), "rm", "-r", "-q", f"desktop/origins/local_{U4}.json"], check=True)
    subprocess.run(["git", "-C", str(work), "-c", "user.name=deneme", "-c", "user.email=deneme@ornek.invalid", "commit", "-q", "-m", "eski sürüm köken yazmamış"], check=True)
    subprocess.run(["git", "-C", str(work), "push", "-q"], check=True)
    shutil.rmtree(work)
    a.write(a.transcript(demo(a), S4), lines("yalniz-a-diskinde", 2))
    done = run(a, "preview")
    origins = [line.split("\t") for line in done.stdout.splitlines() if line.startswith("gelecek-köken")]
    check(done.returncode == 0 and any(U4 in item[1] and item[2] == "Mac-B" for item in origins),
          f"köken dosyası olmayan gelmemiş oturumun ilk Mac'i, kaydı gönderen Mac olmalı: {origins} {done.stderr[-200:]}")
    check(f"son-devam\t{S4}\tMac-B" in done.stdout, f"dökümü GitHub'da olmayan oturumun son devam ettiği Mac, kaydı gönderen Mac olmalı: {done.stdout[-300:]}")
    print("E32 bilinmeyen köken: dökümsüz oturumun ilk ve son Mac'i ilk eşitleyenden ve kaydı gönderenden bulunur: tamam")


def archive_from_app(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Arşivlenecek")
    for mac in (a, b):
        mac.second().mkdir(parents=True, exist_ok=True)
    both_accounts(a, b)

    def listed(folder):
        index = folder / "archived-sessions.idx"
        return json.loads(index.read_text()).get("archived", []) if index.exists() else []

    a.cli("archive", S1, "on")
    first, other = a.read_record(U1), second(a, U1)
    check(first["isArchived"] is True and other is not None and other["isArchived"] is True, "uygulamadan arşivleme bütün hesaplardaki kayda yazılmalı")
    check(first.get("archiveSetAtMs") and first["archiveSetAtMs"] == other["archiveSetAtMs"] and "archivedInTerminalAtMs" not in first,
          "arşiv zamanı Claude'un yazdığı gibi yazılmalı")
    check(f"local_{U1}" in listed(a.records) and f"local_{U1}" in listed(a.second()), "Claude'un arşiv dizini iki hesapta da güncellenmeli")
    a.sync()
    b.sync()
    check(b.read_record(U1)["isArchived"] is True and second(b, U1)["isArchived"] is True, "arşiv öteki Mac'te iki hesaba da gitmeli")
    check(f"local_{U1}" in listed(b.records), "öteki Mac'te Claude'un arşiv dizini de güncellenmeli")
    time.sleep(0.05)
    b.cli("archive", S1, "off")
    b.sync()
    a.sync()
    check(a.read_record(U1)["isArchived"] is False and second(a, U1)["isArchived"] is False, "sonra yapılan arşivden çıkarma her yerde kazanmalı")
    check(f"local_{U1}" not in listed(a.records) and f"local_{U1}" not in listed(a.second()), "arşivden çıkınca Claude'un dizininden de çıkmalı")
    a.cli("archive", S1, "on", claude="open", expect=1)
    check(a.read_record(U1)["isArchived"] is False, "Claude o hesapla açıkken arşiv değişmemeli")
    for account in (ACCOUNT, ACCOUNT2):
        a.assign(S1, account, "off")
    a.sync()
    for account in (ACCOUNT, ACCOUNT2):
        a.assign(S1, account, "on")
    a.cli("archive", S1, "on")
    a.sync()
    b.sync()
    check(all(mac.read_record(U1)["isArchived"] is True and second(mac, U1)["isArchived"] is True for mac in (a, b)), "silinmiş oturum geri getirilip arşivlenince iki Mac'te de arşivli açılmalı")
    for account in (ACCOUNT, ACCOUNT2):
        a.assign(S1, account, "off")
    a.sync()
    b.sync()
    check(not (b.records / f"local_{U1}.json").exists() and second(b, U1) is None, "arşivli oturum her hesaptan silinebilmeli")
    print("E33 uygulamadan arşivleme: bütün hesaplara ve Claude'un dizinine yazılır, öteki Mac'e gider, sonraki değişiklik kazanır: tamam")


def purge_disk(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Dosyası silinecek")
    a.sync()
    b.sync()
    a.assign(S1, ACCOUNT, "off")
    a.record(U2, cliSessionId=S2, cwd=a.home + "/Projects/demo", title="Dökümü hiç olmamış", lastActivityAt=90)
    a.write(a.history / S2 / "yan@v1", b"yan dosya")
    start(a, S3, U3, title="Henüz eşitlenmemiş")
    query = base / "sorgu.json"
    query.write_text('[{"sort":"size"}]')
    where = lambda mac, key: sorted(row["id"] for row in json.loads(mac.cli("table", str(query)))["all"] if row[key])
    check(where(a, "onlyHere") == [S3], f"GitHub'a gitmemiş oturum yalnız burada görünmeli, dökümü olmayan görünmemeli: {where(a, 'onlyHere')}")
    a.sync()
    check(where(a, "onlyHere") == [], f"eşitlenince yalnız burada sayılmamalı: {where(a, 'onlyHere')}")
    b.sync()
    remote_only = lambda mac: where(mac, "onlyRemote")
    check(a.transcript(demo(a), S1).exists() and b.transcript(demo(b), S1).exists(), "silmeden önce dosya iki Mac'te de olmalı")
    check(remote_only(a) == remote_only(b) == [], f"dosyası burada duran ya da hiç olmayan oturum yalnız GitHub'da sayılmamalı: {remote_only(a)} {remote_only(b)}")
    a.cli("purge", S1, "disk")
    a.sync()
    check(remote_only(a) == [S1], f"diskten silinen oturum yalnız GitHub'da görünmeli: {remote_only(a)}")
    names = tree(base)
    check(not a.transcript(demo(a), S1).exists(), "dosya bu Mac'ten silinmeli")
    check(any(S1 in n and n.startswith("projects/") for n in names), "GitHub'daki yedek kalmalı")
    check(any(n.startswith(f"purged/disk/{S1}") for n in names), "diskten silme işareti GitHub'a gitmeli")
    check(any((a.state / "trash" / "purged").rglob(f"*{S1}.jsonl")), "silinen dosya uygulamanın çöpüne taşınmalı")
    b.sync()
    check(not b.transcript(demo(b), S1).exists(), "dosya öteki Mac'ten de silinmeli")
    check(tree(base) == names, "öteki Mac hiçbir şeyi geri göndermemeli ya da kaldırmamalı")
    a.assign(S1, ACCOUNT, "on")
    a.sync()
    check(a.transcript(demo(a), S1).exists(), "bir hesapta yeniden açılınca dosya GitHub'dan geri inmeli")
    check(not any(n.startswith("purged/disk/") for n in tree(base)), "yeniden açılınca diskten silme işareti kalkmalı")
    b.sync()
    check(b.transcript(demo(b), S1).exists(), "öteki Mac'e de geri inmeli")
    print("E34 diskten silme: iki Mac'ten silinir, GitHub'da kalır, yeniden açılınca geri iner: tamam")


def purge_all(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Her yerden silinecek")
    start(a, S2, U2, title="Kalacak")
    a.sync()
    b.sync()
    a.assign(S1, ACCOUNT, "off")
    a.sync()
    b.sync(claude="open", expect=None)
    check((b.records / f"local_{U1}.json").exists(), "Claude açıkken öteki Mac'te kayıt yerinde beklemeli")
    a.cli("purge", S1, "all")
    a.sync()
    names = tree(base)
    gone = lambda listing: not any((S1 in n or U1 in n) for n in listing if not n.startswith("purged/"))
    check(gone(names), f"GitHub'ın son hâlinde oturumun dosyası ve kaydı kalmamalı: {[n for n in names if S1 in n or U1 in n]}")
    check(any(n.startswith(f"purged/all/{S1}") for n in names) and any(n.startswith(f"purged/all/local_{U1}") for n in names), "her yerden silme işareti kalmalı")
    check(any(S2 in n for n in names) and a.transcript(demo(a), S2).exists(), "öteki oturuma dokunulmamalı")
    parked = lambda mac: list((mac.state / "removed").rglob(f"local_{U1}.json"))
    check(not a.transcript(demo(a), S1).exists() and not parked(a) and not (a.records / f"local_{U1}.json").exists(), "bu Mac'te dosya ve kayıtlar silinmeli")
    report = b.sync(claude="open", expect=None)
    check(gone(tree(base)), "Claude açıkken bekleyen kayıt GitHub'a geri gönderilmemeli")
    check((b.records / f"local_{U1}.json").exists() and b.transcript(demo(b), S1).exists(),
          "Claude o hesapla açıkken kayıt da dosya da beklemeli")
    check(report["removalsWaiting"] == 1, f"Claude açık olduğu için bekleyen silme bildirilmeli: {report['removalsWaiting']}")
    report = b.sync()
    check(report["removalsWaiting"] == 0, f"silme bitince bildirim kalkmalı: {report['removalsWaiting']}")
    check(not b.transcript(demo(b), S1).exists() and not parked(b) and not (b.records / f"local_{U1}.json").exists(), "öteki Mac'te de dosya ve kayıtlar silinmeli")
    check(gone(tree(base)), "öteki Mac hiçbir şeyi geri göndermemeli")
    a.sync()
    b.sync()
    check(gone(tree(base)) and b.transcript(demo(b), S2).exists(), "sonraki eşitlemelerde de geri gelmemeli, öteki oturum yerinde kalmalı")
    print("E35 her yerden silme: GitHub'ın son hâlinden ve iki Mac'ten silinir, geri gelmez, öteki oturuma dokunmaz: tamam")


def short_side(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Öteki taraf yeni")
    start(a, S2, U2, title="Bu taraf yeni")
    a.sync()
    b.sync()
    common = {session: a.transcript(demo(a), session).read_bytes() for session in (S1, S2)}
    there = {S1: lines("a-uzun", 9, day=9), S2: lines("a-eski-uzun", 9, day=4)}
    here = {S1: lines("b-kisa", 2, day=5), S2: lines("b-yeni-kisa", 2, day=8)}
    for session in (S1, S2):
        a.append(a.transcript(demo(a), session), there[session])
        b.append(b.transcript(demo(b), session), here[session])
    a.write(a.history / S1 / "yedek@v1", b"a tarafinin uzun yedegi, " * 4)
    b.write(b.history / S1 / "yedek@v1", b"b tarafinin kisa yedegi")
    a.sync()
    report = b.sync()
    forks = {fork["session"]: fork for fork in report["forks"]}
    check(set(forks) == {S1, S2} and not report["problems"] and not report["conflicts"], f"buradaki devam kısayken de iki konuşma çatallanmalı: {report['forks']} {report['problems']}")
    read = lambda mac, session: mac.transcript(demo(mac), session).read_bytes()
    results = {S1: common[S1] + there[S1], forks[S1]["fork"]: common[S1] + here[S1], S2: common[S2] + here[S2], forks[S2]["fork"]: common[S2] + there[S2]}
    check(forks[S1]["keptLocal"] is False and forks[S2]["keptLocal"] is True, f"yeni olan taraf konuşmanın kendisi kalmalı: {forks}")
    check(all(read(b, session) == data for session, data in results.items()), "iki tarafın devamı da burada durmalı")
    check(all(content(base, f"projects/_home-Projects-demo/{session}.jsonl") == data for session, data in results.items()), "iki tarafın devamı da GitHub'da durmalı")
    check((b.history / S1 / "yedek@v1").read_bytes() == b"a tarafinin uzun yedegi, " * 4, "iki yerde farklı dosya yedeğinde GitHub'daki geçmeli")
    check(any(path.read_bytes() == b"b tarafinin kisa yedegi" for path in (b.state / "trash").rglob("yedek@v1")), "yerine konan yedek çöp klasöründe durmalı")
    a.sync()
    check(all(read(a, session) == data for session, data in results.items()), "öteki Mac de aynı sonuca varmalı")
    b.sync()
    quiet(a, b)
    check(run(b, "preview").stdout.strip() == "", "çözüldükten sonra önizlemede bekleyen dosya kalmamalı")
    print("E36 iki Mac'te ayrışan konuşma ve dosya yedeği, buradaki devam kısayken de aynı eşitlemede çözülür: tamam")


def no_transcript(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Ortak")
    a.sync()
    b.sync()
    b.record(U2, cliSessionId=S2, cwd=b.home + "/Projects/eski", title="Konuşması hiçbir yerde yok", lastActivityAt=50, completedTurns=1)
    b.sync()
    coming = lambda: [line for line in run(a, "preview").stdout.splitlines() if line.startswith(("gelecek-", "açılacak-klasör", "son-devam"))]
    found = coming()
    check(any(line.startswith("gelecek-kayıt") and U2 in line for line in found) and any(line.startswith("açılacak-klasör") and line.endswith("/Projects/eski") for line in found),
          f"konuşması GitHub'da olmayan oturum ve klasörü de gelecek görünmeli: {found}")
    report = a.sync(expect=None)
    check(report["recordsAdded"] == 1 and report["recordsPending"] == 0 and a.read_record(U2)["cliSessionId"] == S2 and a.read_record(U2)["cwd"] == a.home + "/Projects/eski",
          f"konuşması hiçbir yerde olmayan oturum öteki Mac'e eklenmeli: {report['recordsAdded']} {report['recordsPending']}")
    row = a.rows()[S2]
    check(row["on"] == [ACCOUNT] and row["title"] == "Konuşması hiçbir yerde yok" and not list(a.projects.rglob(f"{S2}.jsonl")), f"tabloda açık görünmeli, konuşma dosyası uydurulmamalı: {row}")
    check(not any(line.startswith("gelecek-") for line in coming()), "eklendikten sonra gelecek görünmemeli")
    quiet(a, b)
    b.write(b.transcript(demo(b), S2), lines("sonradan", 3))
    b.rewrite(U2, lastActivityAt=90, completedTurns=2)
    b.sync()
    report = a.sync()
    check(a.transcript(demo(a), S2).read_bytes() == b.transcript(demo(b), S2).read_bytes() and report["recordsUpdated"] == 1 and a.read_record(U2)["completedTurns"] == 2,
          f"konuşma sonradan oluşursa öteki Mac'e de inmeli: {report['downloadedFiles']} {report['recordsUpdated']}")
    start(b, S3, U3, title="Konuşması GitHub'da")
    b.sync()
    a.live.mkdir(parents=True, exist_ok=True)
    (a.live / "1.json").write_text(json.dumps({"pid": os.getpid(), "sessionId": S3, "status": "busy"}))
    report = a.sync()
    check(report["recordsPending"] == 1 and not (a.records / f"local_{U3}.json").exists() and not a.transcript(demo(a), S3).exists(),
          f"konuşması GitHub'da olup buraya inememiş oturumun kaydı beklemeli: {report['recordsPending']}")
    check(not any(line.startswith("gelecek-kayıt") and U3 in line for line in coming()), f"konuşması inememiş oturum gelecek görünmemeli: {coming()}")
    (a.live / "1.json").unlink()
    report = a.sync()
    check(report["recordsAdded"] == 1 and report["recordsPending"] == 0 and a.transcript(demo(a), S3).read_bytes() == b.transcript(demo(b), S3).read_bytes(), "konuşması inince kaydı eklenmeli")
    whole = lines("yarisi-burada", 4)
    b.write(b.transcript(demo(b), S6), whole)
    b.record(U6, cliSessionId=S6, cwd=b.home + "/Projects/demo", title="Yarısı burada, açık", lastActivityAt=70, completedTurns=1)
    a.write(a.transcript(demo(a), S6), b"".join(whole.splitlines(keepends=True)[:2]))
    (a.live / "1.json").write_text(json.dumps({"pid": os.getpid(), "sessionId": S6, "status": "busy"}))
    b.sync()
    report = a.sync()
    check(report["recordsPending"] == 1 and not (a.records / f"local_{U6}.json").exists() and a.transcript(demo(a), S6).read_bytes() != whole,
          f"devamı inememiş açık konuşmanın kaydı beklemeli: {report['recordsPending']}")
    (a.live / "1.json").unlink()
    report = a.sync()
    check(report["recordsAdded"] == 1 and a.transcript(demo(a), S6).read_bytes() == whole, "devamı inince kaydı eklenmeli")
    b.record(U4, cliSessionId=S4, cwd=b.home + "/Projects/demo", title="Öteki Mac'te Claude'dan silinmiş", lastActivityAt=40, completedTurns=1)
    (a.records / f"deleted_{U4}").write_text("99999999999999")
    b.sync()
    report = a.sync()
    check(report["recordsDeletedHere"] == 1 and report["recordsAdded"] == 0 and not (a.records / f"local_{U4}.json").exists(), f"bu Mac'te Claude'dan silinmiş konuşmasız oturum geri eklenmemeli: {report['recordsDeletedHere']} {report['recordsAdded']}")
    b.sync()
    b.record(U5, cliSessionId=S5, cwd=b.home + "/Projects/demo", title="Kapatılıp açılan", lastActivityAt=30, completedTurns=1)
    b.sync()
    check(a.sync()["recordsAdded"] == 1 and a.rows()[S5]["on"] == [ACCOUNT], "ikinci konuşmasız oturum da eklenmeli")
    a.assign(S5, ACCOUNT, "off")
    a.sync()
    report = b.sync()
    check(report["recordsRemoved"] == 1 and not (b.records / f"local_{U5}.json").exists() and b.rows()[S5]["on"] == [], f"konuşmasız oturum kapatılınca öteki Mac'te de kapanmalı: {report['recordsRemoved']}")
    a.assign(S5, ACCOUNT, "on")
    a.sync()
    report = b.sync()
    check(report["recordsRestored"] == 1 and report["recordsPending"] == 0 and (b.records / f"local_{U5}.json").exists() and b.rows()[S5]["on"] == [ACCOUNT],
          f"konuşmasız oturum yeniden açılınca öteki Mac'te de geri gelmeli: {report['recordsRestored']} {report['recordsPending']}")
    quiet(a, b)
    print("E37 konuşması hiçbir yerde olmayan oturum da öteki Mac'e gider; GitHub'da olup inememiş konuşmanın kaydı bekler: tamam")


def whole_session(base):
    a, b = fresh(base, "MacA", "MacB")
    parts = [f"eeeeeeee-0000-4000-8000-00000000000{n}" for n in range(1, 10)]
    ids = [f"ffffffff-0000-4000-8000-00000000000{n}" for n in range(1, 10)]
    for number, session in enumerate(parts, 1):
        a.write(a.transcript(demo(a), session), lines(f"bolum-{number}", 4, day=number))
    place = {"cwd": a.home + "/Projects/demo", "titleSource": "auto"}
    listed = lambda folder: {path.name[6:-5] for path in folder.glob("local_*.json")}
    a.record(U1, cliSessionId=parts[1], priorCliSessionIds=[parts[0]], title="Eski bölüm", lastActivityAt=100, completedTurns=2, **place)
    a.record(U2, cliSessionId=parts[2], priorCliSessionIds=[parts[1]], title="Yeni bölüm", lastActivityAt=200, completedTurns=3, **place)
    a.record(U3, cliSessionId=parts[1], title="Yinelenen", lastActivityAt=50, completedTurns=1, **place)
    a.record(U4, cliSessionId=parts[1], priorCliSessionIds=[S4], title="Konuşması olmayan bölüm", lastActivityAt=40, completedTurns=1, **place)
    a.second().mkdir(parents=True)
    check(len(a.rows()) == 1, "aynı konuşmanın kayıtları tek oturum sayılmalı")
    a.assign(parts[2], ACCOUNT2, "on")
    check(listed(a.second()) == {U1, U2}, f"oturum öteki hesaba bütün bölümleriyle, gereksiz kayıt olmadan eklenmeli: {listed(a.second())}")
    a.assign(parts[2], ACCOUNT, "off")
    check(listed(a.records) == set() and listed(a.second()) == {U1, U2}, "ilk hesapta kapatılınca bütün bölümler öteki hesapta kalmalı")
    a.sync()
    b.sync()
    check(listed(b.second()) == {U1, U2} and listed(b.records) == set(), "öteki Mac'te de bütün bölümler öteki hesapta olmalı")

    old = dict(cliSessionId=parts[4], priorCliSessionIds=[parts[3]], title="Eski", lastActivityAt=300, completedTurns=2, **place)
    new = dict(cliSessionId=parts[5], priorCliSessionIds=[parts[4]], title="Yeni", lastActivityAt=400, completedTurns=3, **place)
    stored = lambda uuid, values: {"sessionId": f"local_{uuid}", "isArchived": False, **values}
    a.record(ids[0], **old)
    put(a, ids[1], stored(ids[1], new))
    a.assign(parts[5], ACCOUNT, "off")
    check({ids[0], ids[1]} <= listed(a.second()) and ids[0] not in listed(a.records), "eski bölüm yalnız kapatılan hesaptaysa açık kalan hesaba geçmeli")
    a.assign(parts[5], ACCOUNT, "on")
    check({ids[0], ids[1]} <= listed(a.records), "yeniden açılınca iki bölüm de gelmeli")
    a.assign(parts[5], ACCOUNT2, "off")
    check({ids[0], ids[1]} <= listed(a.records) and not {ids[0], ids[1]} & listed(a.second()), "öteki hesap kapatılınca bütün bölümler burada kalmalı")

    old.update(cliSessionId=parts[7], priorCliSessionIds=[parts[6]])
    new.update(cliSessionId=parts[8], priorCliSessionIds=[parts[7]])
    a.record(ids[2], **old)
    put(a, ids[3], stored(ids[3], new))
    (a.second() / f"deleted_{ids[2]}").write_text("1786476315070")
    a.assign(parts[8], ACCOUNT, "off")
    check(ids[3] in listed(a.second()) and ids[2] not in listed(a.second()), "o hesapta bilerek silinmiş bölüm geri getirilmemeli")
    a.sync()
    b.sync()
    quiet(a, b)
    print("E38 oturum hesaba bütün bölümleriyle eklenir, hesaptan çıkınca hiçbir bölümü görünmez kalmaz: tamam")


def closed_ahead(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Ortak")
    start(a, S2, U2, title="Claude açıkken")
    both_accounts(a, b)
    def carry_on(uuid, session, earlier):
        a.write(a.transcript(demo(a), session), lines(f"yeni-bolum-{session[-1]}", 5, day=3))
        a.rewrite(uuid, cliSessionId=session, priorCliSessionIds=[earlier], lastActivityAt=900, completedTurns=5)
    carry_on(U1, S3, S1)
    a.assign(S3, ACCOUNT, "off")
    a.sync()
    check(second(a, U1)["cliSessionId"] == S3 and second(a, U1)["completedTurns"] == 5, f"kapatılan hesapta kalan yeni bölüm açık kalan hesaba geçmeli: {second(a, U1)}")
    b.sync()
    check(second(b, U1)["cliSessionId"] == S3 and not (b.records / f"local_{U1}.json").exists(), "öteki Mac'te de geçmeli")
    carry_on(U2, S4, S2)
    a.assign(S4, ACCOUNT, "off")
    a.config(ACCOUNT2)
    report = a.sync(claude="open")
    check(report["recordsWaiting"] == 1 and second(a, U2)["cliSessionId"] == S2, f"Claude açık kalan hesapla açıkken beklemeli: {report['recordsWaiting']}")
    a.config(None)
    a.sync()
    check(second(a, U2)["cliSessionId"] == S4, "Claude kapanınca geçmeli")
    b.sync()
    quiet(a, b)
    put(a, U1, {**second(a, U1), "lastActivityAt": 2000, "completedTurns": 9})
    a.sync()
    b.sync()
    check(second(a, U1)["completedTurns"] == 9 and second(b, U1)["completedTurns"] == 9, "kapatılan hesapta kalan eski kopya yeni olanı geri çekmemeli")
    quiet(a, b)
    print("E39 eşitlenmeden kapatılan hesaptaki yeni bölüm açık kalan hesaba geçer, eski kopya yeniyi geri çekmez: tamam")


def pinned(base):
    a, b = fresh(base, "MacA", "MacB")
    copy = dict(pinCopyId="cse_kopya", bridgeSessionIds=["cse_kopya"])
    start(a, S1, U1, title="Sonradan pinlenecek", isStarred=False)
    start(a, S2, U2, title="Baştan pinli", isStarred=True, **copy)
    start(a, S3, U3, title="Claude açıkken pinlenecek")
    start(a, S4, U4, title="İki hesapta farklı", isStarred=True)
    a.second().mkdir(parents=True)
    put(a, U4, {**a.read_record(U4), "isStarred": False})
    both_accounts(a, b)
    pin = lambda record: record.get("isStarred") is True
    everywhere = lambda uuid: [pin(record) for record in (a.read_record(uuid), second(a, uuid), b.read_record(uuid), second(b, uuid))]
    marker = lambda uuid: json.loads(content(base, f"desktop/pins/local_{uuid}.json") or b"null")
    check(everywhere(U2) == [True] * 4 and everywhere(U4) == [True] * 4, f"bir hesapta pinli oturum her hesapta ve her Mac'te pinli olmalı: {everywhere(U2)} {everywhere(U4)}")
    check(everywhere(U1) == [False] * 4 and marker(U1) is None and marker(U2) == {"pinned": True}, "hiç pinlenmemiş oturum için GitHub'a bir şey yazılmamalı")
    sent = json.loads(content(base, f"desktop/{ACCOUNT}/{ORGANIZATION}/local_{U2}.json"))
    check("isStarred" not in sent and "pinCopyId" not in sent and "pinCopyId" not in second(a, U2), "pinin sunucudaki kopyası hesaba özel kalmalı")
    check(a.read_record(U2)["pinCopyId"] == "cse_kopya", "pini değişmeyen kayda dokunulmamalı")
    quiet(a, b)

    a.rewrite(U1, isStarred=True)
    report = a.sync()
    check(report["pinsSent"] == 1 and pin(second(a, U1)), "pinlenen oturum aynı eşitlemede öteki hesapta da pinlenmeli")
    b.sync()
    check(everywhere(U1) == [True] * 4, f"pin öteki Mac'e de gitmeli: {everywhere(U1)}")
    put(b, U1, {**second(b, U1), "isStarred": False})
    b.sync()
    a.sync()
    check(everywhere(U1) == [False] * 4 and marker(U1) == {"pinned": False}, f"bir yerde kaldırılan pin her yerden kalkmalı: {everywhere(U1)}")
    put(a, U2, {**second(a, U2), "isStarred": False})
    a.sync()
    b.sync()
    check(everywhere(U2) == [False] * 4 and "pinCopyId" not in a.read_record(U2), "pini değişen kayıtta sunucu kopyasının kimliği kalmamalı; yoksa Claude eski pini geri getirir")
    quiet(a, b)

    a.rewrite(U3, isStarred=True)
    a.config(ACCOUNT2)
    report = a.sync(claude="open")
    check(report["recordsWaiting"] == 1 and not pin(second(a, U3)), f"Claude o hesapla açıkken pin beklemeli: {report['recordsWaiting']}")
    check(a.sync(claude="open")["recordsWaiting"] == 1 and pin(a.read_record(U3)), "bekleyen hesabın eski hâli yeni pini geri almamalı")
    a.config(None)
    a.sync()
    b.sync()
    check(everywhere(U3) == [True] * 4, "Claude kapanınca pin o hesaba da geçmeli")

    a.assign(S3, ACCOUNT2, "off")
    a.sync()
    a.rewrite(U3, isStarred=False)
    a.sync()
    a.assign(S3, ACCOUNT2, "on")
    a.sync()
    b.sync()
    check(everywhere(U3) == [False] * 4, "hesap kapalıyken kaldırılan pin, oturum orada yeniden açılınca geri gelmemeli")
    start(a, S5, U5, title="Yeni hesaba pinli", isStarred=True)
    a.assign(S5, ACCOUNT2, "on")
    check(pin(second(a, U5)), "pinli oturum öteki hesaba pinli eklenmeli")
    rows = a.rows()
    check(rows[S5]["pinned"] and rows[S4]["pinned"] and not rows[S1]["pinned"], "tabloda pin doğru görünmeli")
    a.sync()
    b.sync()

    a.rewrite(U1, isStarred=True)
    hook = base / "remote.git" / "hooks" / "pre-receive"
    hook.parent.mkdir(exist_ok=True)
    once = base / "bir-kez-reddedildi"
    hook.write_text(f"#!/bin/sh\nif [ ! -e '{once}' ]; then touch '{once}'; echo '! [rejected] main -> main (fetch first)' >&2; exit 1; fi\nexit 0\n")
    hook.chmod(0o755)
    a.sync()
    b.sync()
    check(once.exists() and everywhere(U1) == [True] * 4, f"öteki Mac önce gönderdiği için reddedilen pin kaybolmamalı: {everywhere(U1)}")
    hook.write_text("#!/bin/sh\nexit 1\n")
    a.rewrite(U1, isStarred=False)
    run(a, "sync")
    hook.unlink()
    a.sync()
    b.sync()
    check(everywhere(U1) == [False] * 4, f"gönderimi yarıda kalan değişiklik sonraki eşitlemede kaybolmamalı: {everywhere(U1)}")
    a.rewrite(U1, isStarred=True)
    a.sync()
    b.sync()
    start(a, S6, U6, title="Kapalı kopyası eskiden pinli")
    a.assign(S6, ACCOUNT2, "on")
    a.sync()
    a.assign(S6, ACCOUNT2, "off")
    a.sync()
    stale = a.parked(ACCOUNT2, ORGANIZATION2) / f"local_{U6}.json"
    stale.write_text(json.dumps({**json.loads(stale.read_text()), "isStarred": True}))
    a.assign(S6, ACCOUNT2, "on")
    a.sync()
    b.sync()
    check(everywhere(U6) == [False] * 4, f"pinsiz bilinen oturumu, yeniden açılan eski bir kopya pinlememeli: {everywhere(U6)}")
    quiet(a, b)
    print("E40 pin: bir yerde pinlenen her hesapta ve Mac'te pinlenir, kaldırılan her yerden kalkar, Claude açıkken bekler: tamam")


def quiet_lines(base):
    a, b = fresh(base, "MacA", "MacB")
    names = {S1: U1, S2: U2, S3: U3, S4: U4, S5: U5, S6: U6}
    for session, uuid in names.items():
        start(a, session, uuid, title=f"Oturum {session[-1]}")
    a.sync()
    b.sync()
    def inner(tag):
        rows = [{"type": "last-prompt", "leafUuid": tag}, {"type": "bridge-session", "bridgeSessionId": "cse_" + tag, "sessionId": tag},
                {"type": "api-request-route", "provider": "p"}, {"type": "cost-state", "totalCostUSD": len(tag), "note": tag},
                {"type": "queue-operation", "operation": "enqueue", "timestamp": "2026-12-12T10:00:00.000Z", "content": "<task-notification>" + tag}]
        return "".join(json.dumps(row) + "\n" for row in rows).encode()
    path = lambda mac, session: mac.transcript(demo(mac), session)
    read = lambda mac, session: path(mac, session).read_bytes()
    look = lambda mac: run(mac, "preview").stdout.strip()
    stored = lambda session: content(base, f"projects/_home-Projects-demo/{session}.jsonl")
    common = {session: read(a, session) for session in names}

    a.append(path(a, S1), inner("a1"))
    a.write(a.history / S1 / "yedek@v1", b"yedek")
    check(look(a) == "", f"yalnız Claude'un iç satırları eklenen oturum ileride sayılmamalı: {look(a)}")
    check(a.sync()["uploadedFiles"] == 2 and stored(S1) == common[S1] + inner("a1"), "iç satırlar yine de eşitlemede gitmeli")
    check(look(b) == "", f"GitHub'daki iç satırlar bu Mac'te ileride sayılmamalı: {look(b)}")

    real, left = lines("a-gercek", 9, day=9), lines("b-gercek", 9, day=8)
    a.append(path(a, S2), real)
    b.append(path(b, S2), inner("b2"))
    a.append(path(a, S3), inner("a3"))
    b.append(path(b, S3), left)
    a.append(path(a, S4), inner("a4"))
    b.append(path(b, S4), inner("b4-daha-uzun-bir-ic-satir"))
    both = lines("iki-yerde-ayni", 5, day=7)
    a.append(path(a, S5), inner("a5") + both)
    b.append(path(b, S5), both + inner("b5"))
    a.append(path(a, S6), real)
    b.append(path(b, S6), inner("b6") + left)
    a.sync()
    seen = {line.split("\t")[0]: line.split("\t")[1] for line in look(b).splitlines()}
    check(seen.get(S2, "").startswith("inecek"), f"buradaki yalnız iç satırsa GitHub ileride görünmeli: {seen}")
    check(seen.get(S3, "").startswith("gidecek"), f"GitHub'daki yalnız iç satırsa burası ileride görünmeli: {seen}")
    check(S4 not in seen and S5 not in seen and S1 not in seen, f"iki tarafta da yeni mesaj yoksa oturum bekliyor görünmemeli: {seen}")
    check("çatal" in seen.get(S6, ""), f"iki tarafta da ayrı mesaj varsa çatal görünmeli: {seen}")
    report = b.sync()
    check([fork["session"] for fork in report["forks"]] == [S6] and not report["problems"], f"yalnız iki tarafta da ayrı mesajı olan konuşma çatallanmalı: {report['forks']} {report['problems']}")
    check(read(b, S2) == common[S2] + real and any(p.read_bytes() == common[S2] + inner("b2") for p in (b.state / "trash").rglob(f"{S2}.jsonl")),
          "gerçek devam alınmalı, yerine konan dosya çöp klasöründe durmalı")
    check(read(b, S3) == common[S3] + left and stored(S3) == common[S3] + left, "buradaki gerçek devam GitHub'a gitmeli")
    check(len(b.fork_records(U6)) == 1 and all(not b.fork_records(names[s]) for s in (S1, S2, S3, S4, S5)), "boş çatal kaydı açılmamalı")
    a.sync()
    b.sync()
    check(all(read(a, session) == read(b, session) for session in names), "iki Mac aynı dosyalarda buluşmalı")
    quiet(a, b)
    check(look(a) == "" and look(b) == "", f"eşitlemeden sonra iki Mac'te de bekleyen görünmemeli: {look(a)} {look(b)}")

    typed = json.dumps({"type": "queue-operation", "operation": "enqueue", "timestamp": "2026-12-12T11:00:00.000Z", "content": "yazıp beklettiğim mesaj"}).encode() + b"\n"
    a.append(path(a, S1), typed)
    check("gidecek" in look(a), "yazılıp kuyrukta bekleyen kullanıcı mesajı yeni sayılmalı")
    a.sync()
    b.live.mkdir(parents=True, exist_ok=True)
    (b.live / f"{os.getpid()}.json").write_text(json.dumps({"pid": os.getpid(), "sessionId": S2, "status": "busy"}))
    a.append(path(a, S2), inner("a2"))
    a.sync()
    b.sync()
    report = b.sync()
    check(report["live"] == [], f"açık oturumda yalnız iç satır bekliyorsa bekliyor denmemeli: {report['live']}")
    b.append(path(b, S2), lines("b-calisiyor", 2, day=11))
    check("çalışıyor" in look(b), f"çalışan oturum ayrı işaretlenmeli: {look(b)}")
    report = b.sync()
    check(report["live"] == [] and stored(S2) == read(b, S2), f"açık oturumun yeni mesajları, GitHub'da yalnız iç satır varken beklemeden gitmeli: {report['live']}")
    (b.live / f"{os.getpid()}.json").unlink()
    a.sync()
    b.sync()
    a.sync()
    quiet(a, b)

    both_accounts(a, b)
    a.config(ACCOUNT)
    b.rewrite(U3, lastFocusedAt=5, armedWorkAtQuit=True)
    b.sync()
    check(a.sync(claude="open")["recordsWaiting"] == 0, "yalnız iç alanı değişen kayıt için Claude'u yeniden başlat denmemeli")
    b.append(path(b, S3), lines("b-ilerledi", 2, day=13))
    b.rewrite(U3, lastActivityAt=99000, completedTurns=40)
    b.sync()
    check(a.sync(claude="open")["recordsWaiting"] == 0 and read(a, S3) == read(b, S3), "yalnız yeni mesaj gelen oturum için yeniden başlatma istenmemeli; Claude dökümü kendisi izler")
    check(a.read_record(U3).get("completedTurns") != 40, "Claude o hesapla açıkken kaydı yine de değiştirilmemeli")
    b.rewrite(U3, title="Yeni ad", titleSource="user", titleSetAtMs=99)
    b.sync()
    check(a.sync(claude="open")["recordsWaiting"] == 1, "adı değişen kayıt Claude açıkken bekliyor görünmeli")
    a.config(None)
    a.sync()
    check(a.read_record(U3)["completedTurns"] == 40 and a.read_record(U3)["title"] == "Yeni ad", "Claude kapanınca kayıt tamamlanmalı")
    b.sync()
    quiet(a, b)

    empty, full = (f"eeeeeeee-0000-4000-8000-00000000000{n}" for n in (1, 2))
    a.write(path(a, full), lines("temizlenmis", 3, day=12))
    a.write(path(a, empty), inner("bos"))
    a.rewrite(U4, cliSessionId=full, priorCliSessionIds=[S4], priorCliSessionLeftAt={S4: 200}, lastActivityAt=900)
    put(a, U4, {**second(a, U4), "cliSessionId": empty, "priorCliSessionIds": [S4], "priorCliSessionLeftAt": {S4: 200}, "lastActivityAt": 800})
    report = a.sync()
    check(report["recordsForked"] == 0 and second(a, U4)["cliSessionId"] == full, f"iki hesapta ayrı /clear yapılıp biri boş kalmışsa çatal açılmamalı: {report['forks']}")
    b.sync()
    quiet(a, b)
    print("E41 Claude'un iç satırları ileride sayılmaz, boş çatal açtırmaz, yeniden başlatma istetmez: tamam")


def session_marks(base):
    a, b = fresh(base, "MacA", "MacB")
    bound = dict(remoteMcpServersConfig=[{"name": "Slack", "url": "https://ornek.invalid/mcp", "uuid": "x", "tools": [{"name": "gonder"}]}],
                 enabledMcpTools={"x:gonder": True}, remoteControlUserEnabled=True, bridgeSessionIds=["cse_1"], isStarred=True, pinCopyId="cse_kopya",
                 publishedArtifacts=[{"title": "Rapor", "url": "https://ornek.invalid/a/1", "sourcePath": a.home + "/Projects/demo/rapor.html", "updatedAt": 5}],
                 toolSurfaceSnapshot={"recordedAt": 1})
    start(a, S1, U1, title="İşaretli", **bound)
    start(a, S2, U2, title="İşaretsiz")
    sidebar = {"dframe-local-slice": {"pinnedOrder": [f"code:local_{U1}"]}, "starred-session-groups": [],
               "dframe-group-scopes": {f"{ACCOUNT}/{ORGANIZATION}": {"groups": [{"id": "cg-1", "name": "Arşiv"}], "assignments": {f"code:local_{U2}": "cg-1"}}}}
    config = a.records.parents[2] / "claude_desktop_config.json"
    settings = lambda prefs: json.dumps({"preferences": {"menuBarEnabled": True, "epitaxyPrefs": {**prefs, "fastMode": True, "epitaxy-files-tree-width": 240}}}).encode()
    a.write(config, settings(sidebar))
    mark = lambda host, uuid: f"desktop/marks/{host}/{ACCOUNT}/{ORGANIZATION}/local_{uuid}.json"
    marks = lambda: sorted(name.rsplit("/", 1)[0] for name in tree(base) if name.startswith("desktop/marks/"))
    stored = lambda path: json.loads(content(base, path))
    portable = lambda mac, record: json.loads(json.dumps(record).replace(mac.home, "${HOME}"))
    report = a.sync()
    check(report["marksSent"] == 2 and marks() == sorted([mark("Mac-A", U1), "desktop/marks/Mac-A/sidebar.json"]),
          f"işareti olan her kayıt ve kenar çubuğu için birer dosya gitmeli, işareti olmayan için gitmemeli: {report['marksSent']} {marks()}")
    check(stored(mark("Mac-A", U1)) == portable(a, bound), f"kaydın hesaba özel alanlarının hepsi, yolları ev klasörü işaretiyle gitmeli: {stored(mark('Mac-A', U1))}")
    check({**stored(f"desktop/{ACCOUNT}/{ORGANIZATION}/local_{U1}.json"), **stored(mark("Mac-A", U1))} == portable(a, a.read_record(U1)),
          "GitHub'daki kayıt ile işaret dosyası birlikte kaydın tamamını vermeli")
    check(stored("desktop/marks/Mac-A/sidebar.json") == sidebar, f"pin sırası ve bölümler gitmeli, öteki ayarlar gitmemeli: {stored('desktop/marks/Mac-A/sidebar.json')}")
    report = a.sync()
    check(report["marksSent"] == 0 and report["pushes"] == 0, f"değişmeyen işaret yeniden gönderilmemeli: {report['marksSent']} {report['pushes']}")
    b.sync()
    theirs = b.read_record(U1)
    check("remoteMcpServersConfig" not in theirs and "publishedArtifacts" not in theirs, "öteki Mac'in işaretleri buradaki kayda yazılmamalı")
    check(not (b.records.parents[1] / "marks").exists(), "işaret klasörü hesap sanılıp kayıt klasörü açılmamalı")
    check(stored(mark("Mac-B", U1)) == {key: value for key, value in theirs.items() if key in bound}, f"öteki Mac kendi işaretlerini kendi klasörüne yazmalı: {stored(mark('Mac-B', U1))}")
    check(stored(mark("Mac-A", U1)) == portable(a, bound) and "desktop/marks/Mac-B/sidebar.json" not in marks(), "öteki Mac ilkinin dosyasına dokunmamalı, olmayan ayar için dosya açmamalı")
    report = a.sync()
    check(report["marksSent"] == 0 and a.read_record(U1)["remoteControlUserEnabled"] is True, f"iki Mac birbirinin işaretini yeniden göndermemeli: {report['marksSent']}")
    a.rewrite(U1, remoteControlUserEnabled=False, drop=("pinCopyId",))
    sidebar["dframe-local-slice"]["pinnedOrder"].append(f"code:local_{U2}")
    a.write(config, settings(sidebar))
    quiet = run(a, "preview").stdout.strip()
    check(quiet == "", f"yalnız işareti değişen oturum bekleyen sayılmamalı: {quiet}")
    report = a.sync()
    changed = {**portable(a, bound), "remoteControlUserEnabled": False}
    del changed["pinCopyId"]
    check(report["marksSent"] == 2 and stored(mark("Mac-A", U1)) == changed and stored("desktop/marks/Mac-A/sidebar.json") == sidebar,
          f"değişen işaret ve sıra aynı eşitlemede gitmeli: {report['marksSent']}")
    check(len(parts_of(base, mark("Mac-A", U1))) == 1, f"işaret dosyasında eski parça kalmamalı: {parts_of(base, mark('Mac-A', U1))}")
    a.write(config, b'{"preferences": {"epitaxyPrefs": {"dframe-local-sl')
    report = a.sync()
    check(report["marksSent"] == 0 and stored("desktop/marks/Mac-A/sidebar.json") == sidebar, f"yarım okunan ayar dosyası GitHub'daki kenar çubuğunu boşaltmamalı: {report['marksSent']}")
    a.write(config, settings(sidebar))
    a.assign(S1, ACCOUNT, "off")
    start(a, S3, U3, title="Gönderilmeden çıkarılan", bridgeSessionIds=["cse_3"])
    a.assign(S3, ACCOUNT, "off")
    report = a.sync()
    check(report["marksSent"] == 1 and stored(mark("Mac-A", U1)) == changed and stored(mark("Mac-A", U3)) == {"bridgeSessionIds": ["cse_3"]},
          f"hesaptan çıkarılan oturumun işareti de gitmeli, gitmiş olan GitHub'da kalmalı: {report['marksSent']} {marks()}")
    b.sync(claude="open", expect=None)
    a.cli("purge", S1, "all")
    a.sync()
    left = lambda: [name for name in tree(base) if U1 in name and not name.startswith("purged/")]
    check(left() == [], f"her yerden silinen oturumun işaretleri de son hâlden kalkmalı: {left()}")
    b.sync(claude="open", expect=None)
    check((b.records / f"local_{U1}.json").exists() and left() == [], f"Claude açıkken bekleyen kaydın işareti GitHub'a geri gönderilmemeli: {left()}")
    b.sync()
    a.sync()
    check(left() == [] and marks() == sorted([mark("Mac-A", U3), "desktop/marks/Mac-A/sidebar.json"]), f"silinenin işareti geri gelmemeli, ötekiler kalmalı: {left()} {marks()}")
    print("E42 işaretler: hesaba özel alanlar ve kenar çubuğu Mac başına gider, başka Mac'e yazılmaz, yeniden gönderilmez, silinenle kalkar: tamam")


def live_fork(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Çalışırken iki yanda ilerleyen, buradaki kısa")
    start(a, S2, U2, title="Çalışırken yalnız öteki Mac'te ilerleyen")
    start(a, S3, U3, title="Çalışırken iki yanda ilerleyen, buradaki uzun")
    a.sync()
    b.sync()
    read = lambda mac, session: mac.transcript(demo(mac), session).read_bytes()
    stored = lambda session: content(base, f"projects/_home-Projects-demo/{session}.jsonl")
    sessions = (S1, S2, S3)
    common = {session: read(a, session) for session in sessions}
    there = {S1: lines("a-yeni", 3, day=9), S2: lines("a-yalniz", 3, day=9), S3: lines("a-kisa", 3, day=9)}
    here = {S1: lines("b-kisa", 2, day=10), S2: b"", S3: lines("b-uzun", 6, day=10)}
    for session in sessions:
        a.append(a.transcript(demo(a), session), there[session])
    a.sync()
    b.live.mkdir(parents=True, exist_ok=True)
    for number, session in enumerate(sessions, 1):
        (b.live / f"{number}.json").write_text(json.dumps({"pid": os.getpid(), "sessionId": session, "status": "idle" if session == S2 else "busy"}))
        b.append(b.transcript(demo(b), session), here[session])
    report = b.sync()
    check(report["forks"] == [] and all(read(b, session) == common[session] + here[session] for session in sessions),
          f"çalışan oturumun dökümüne dokunulmamalı, çalışırken çatal açılmamalı: {report['forks']}")
    check(all(stored(session) == common[session] + there[session] for session in sessions), "çalışan oturum GitHub'daki dökümü değiştirmemeli")
    check(sorted(report["live"]) == sorted(f"projects/_home-Projects-demo/{session}.jsonl" for session in sessions), f"üç oturum da bekliyor yazmalı: {report['live']}")
    for number in (1, 2, 3):
        (b.live / f"{number}.json").unlink()
    report = b.sync()
    forks = {fork["session"]: fork for fork in report["forks"]}
    check(set(forks) == {S1, S3} and all(fork["keptLocal"] is True for fork in forks.values()) and not report["problems"],
          f"iş bitince yalnız iki yanda da mesajı olan konuşmalar çatallanmalı: {report['forks']} {report['problems']}")
    check(all(read(b, session) == common[session] + here[session] and read(b, forks[session]["fork"]) == common[session] + there[session] for session in (S1, S3)),
          "son mesajı yeni olan taraf konuşma kalmalı, öteki çatal olmalı")
    check(read(b, S2) == common[S2] + there[S2], "burada mesaj yazılmamış oturuma öteki Mac'in mesajları iş bitince inmeli")
    a.sync()
    check(all(read(a, session) == common[session] + here[session] and read(a, forks[session]["fork"]) == common[session] + there[session] for session in (S1, S3)),
          "öteki Mac de aynı sonuca varmalı")
    b.sync()
    quiet(a, b)
    print("E43 çalışan oturum: çalışırken dokunulmaz; iş bitince iki yanda mesaj varsa çatallanır, yalnız ötekinde varsa iner: tamam")


def purge_unseen(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Öteki Mac'e inmeden silinecek", bridgeSessionIds=["cse_1"])
    start(a, S2, U2, title="Kalacak")
    a.write(a.history / S1 / "yedek@v1", b"yedek")
    a.sync()
    check("bulunamadı" in b.cli("purge", "olmayan", f"local_{U1}", "all", expect=1) and "bulunamadı" in b.cli("purge", S1, "all", expect=1),
          "bu Mac'te olmayan oturum tek kimlikle ya da bozuk kimlikle silinmeye alınmamalı")
    b.cli("purge", S1, f"local_{U1}", "all")
    b.sync()
    names = tree(base)
    gone = lambda listing: not any((S1 in name or U1 in name) for name in listing if not name.startswith("purged/"))
    check(gone(names), f"GitHub'ın son hâlinde oturumun dökümü, yedeği, kaydı ve işareti kalmamalı: {[name for name in names if S1 in name or U1 in name]}")
    check(any(name.startswith(f"purged/all/{S1}") for name in names) and any(name.startswith(f"purged/all/local_{U1}") for name in names), "her yerden silme işaretleri gitmeli")
    check(not b.transcript(demo(b), S1).exists() and not (b.records / f"local_{U1}.json").exists(), "silinen oturum bu Mac'e hiç inmemeli")
    check(b.transcript(demo(b), S2).exists() and (b.records / f"local_{U2}.json").exists(), "öteki oturum inmeli")
    a.sync()
    parked = list((a.state / "removed").rglob(f"local_{U1}.json"))
    check(not a.transcript(demo(a), S1).exists() and not (a.records / f"local_{U1}.json").exists() and not parked and not (a.history / S1).exists(),
          "oturumun durduğu Mac'te de döküm, yedek ve kayıt silinmeli")
    check(a.transcript(demo(a), S2).exists() and (a.records / f"local_{U2}.json").exists(), "orada da öteki oturuma dokunulmamalı")
    b.sync()
    a.sync()
    check(gone(tree(base)), "sonraki eşitlemelerde geri gelmemeli")
    print("E44 yalnız GitHub'da olan oturum indirilmeden her yerden silinir: tamam")


def pin_order(base):
    a, b = fresh(base, "MacA", "MacB")
    sessions = {U1: S1, U2: S2, U3: S3, U4: S4, U5: S5}
    for number, (uuid, session) in enumerate(sessions.items(), 1):
        start(a, session, uuid, title=f"Oturum {number}", isStarred=uuid != U5, lastActivityAt=100 * number)
    keys = lambda *uuids: [f"code:local_{uuid}" if len(uuid) == 36 else uuid for uuid in uuids]
    config = lambda mac: mac.records.parents[2] / "claude_desktop_config.json"
    shared = lambda: json.loads(content(base, "desktop/pins/order.json"))["order"]
    written = {}

    def put(mac, order):
        stored = {"fastMode": True}
        if order is not None:
            stored["dframe-local-slice"] = {"homeProjectsPinnedOrder": [], "pinnedOrder": order}
        mac.write(config(mac), json.dumps({"preferences": {"zoom": 1.25, "epitaxyPrefs": stored}}, indent=2).encode())
        keep(mac)

    def keep(mac):
        written[mac.host] = (config(mac).read_bytes(), config(mac).stat().st_mtime_ns, config(mac).stat().st_ino)

    def synced(mac, **options):
        report = mac.sync(**options)
        if mac.host in written:
            now = (config(mac).read_bytes(), config(mac).stat().st_mtime_ns, config(mac).stat().st_ino)
            check(now == written[mac.host], f"Claude'un ayar dosyasına hiç dokunulmamalı: {mac.host}")
        check("pinOrderWaiting" not in report and "pinOrderApplied" not in report, "pin sırası için Claude beklenmemeli")
        return report

    put(a, keys(U2, U5, "chat:abc", U1))
    report = synced(a)
    check(shared() == [U2, U1, U4, U3] and report["pinOrderSent"] is True,
          f"ilk eşitlemede sıra gitmeli; sırası olmayan pinliler son etkinliğe göre sona eklenmeli, pinli olmayan girmemeli: {shared()}")
    report = synced(a)
    check(report["pushes"] == 0 and report["pinOrderSent"] is False, f"değişmeyen sıra yeniden gönderilmemeli: {report['pushes']}")
    put(b, None)
    report = synced(b)
    check(shared() == [U2, U1, U4, U3] and report["pinOrderSent"] is False, f"ilk kez eşitleyen Mac var olan ortak sırayı değiştirmemeli: {shared()}")
    put(a, keys(U3, U2, U5, "chat:abc", U1, U4))
    synced(a)
    check(shared() == [U3, U2, U1, U4], f"burada değişen sıra gitmeli: {shared()}")
    for state in ("open", "closed"):
        synced(b, claude=state, expect=None)
        check(shared() == [U3, U2, U1, U4], f"öteki Mac'in değişmeyen sırası ortak sırayı bozmamalı ({state}): {shared()}")
    put(b, keys(U4, U2, U3, U1))
    synced(b)
    check(shared() == [U4, U2, U3, U1], f"sonra değiştirenin sırası kalmalı: {shared()}")
    synced(a)
    check(shared() == [U4, U2, U3, U1], f"değişmeyen Mac yeni sırayı geri çevirmemeli: {shared()}")
    a.rewrite(U2, isStarred=False)
    synced(a)
    synced(b)
    check(shared() == [U4, U3, U1] and b.read_record(U2)["isStarred"] is False, f"pini kalkan oturum ortak sıradan çıkmalı: {shared()}")
    b.rewrite(U5, isStarred=True)
    put(b, keys(U5, U4, U2, U3, U1))
    synced(b)
    synced(a)
    check(shared() == [U5, U4, U3, U1] and a.read_record(U5)["isStarred"] is True, f"öteki Mac'te pinlenen oturum sıradaki yeriyle gelmeli: {shared()}")
    hook = base / "remote.git" / "hooks" / "pre-receive"
    hook.parent.mkdir(exist_ok=True)
    once = base / "bir-kez-reddedildi"
    hook.write_text(f"#!/bin/sh\nif [ ! -e '{once}' ]; then touch '{once}'; echo '! [rejected] main -> main (fetch first)' >&2; exit 1; fi\nexit 0\n")
    hook.chmod(0o755)
    put(a, keys(U1, U4, U5, "chat:abc", U3))
    synced(a)
    check(once.exists() and shared() == [U1, U4, U5, U3], f"öteki Mac önce gönderdiği için reddedilen sıra değişikliği kaybolmamalı: {shared()}")
    hook.write_text("#!/bin/sh\nexit 1\n")
    put(a, keys(U5, "chat:abc", U4, U3, U1))
    run(a, "sync")
    hook.unlink()
    synced(a)
    check(shared() == [U5, U4, U3, U1], f"gönderimi yarıda kalan sıra değişikliği sonraki eşitlemede gitmeli: {shared()}")
    put(b, keys(U1, U3, U4, U5))
    synced(b)
    good = config(a).read_bytes()
    a.write(config(a), b'{"preferences": {"epitaxyPrefs": {"dframe-local-sl')
    keep(a)
    config(b).unlink()
    del written[b.host]
    reports = [synced(a), synced(b)]
    check(not config(b).exists(), "olmayan ayar dosyası açılmamalı")
    check(all(not report["problems"] for report in reports) and shared() == [U1, U3, U4, U5],
          f"okunamayan ya da olmayan ayar dosyası ortak sırayı bozmamalı, sorun çıkarmamalı: {shared()} {[report['problems'] for report in reports]}")
    a.write(config(a), good)
    keep(a)
    synced(a)
    check(shared() == [U1, U3, U4, U5], f"ayar dosyası aynı sırayla geri gelince değişiklik sayılmamalı: {shared()}")
    quiet(a, b)
    print("E45 pin sırası: ortak sıra GitHub'da durur, Claude'un ayar dosyasına hiç yazılmaz, sonra değiştiren kazanır: tamam")


def rewound(base):
    a, b = fresh(base, "MacA", "MacB")
    secret = "örnek-gizli 42!"
    stamp = lambda minute: f"2026-12-05T10:{minute:02d}:00.000Z"
    clock = lambda minute: 1796464800000 + minute * 60000
    dump = lambda *items: "".join(json.dumps(item, ensure_ascii=False, separators=(",", ":")) + "\n" for item in items).encode()
    said = lambda uuid, minute, text, kind="user": {"type": kind, "uuid": uuid, "timestamp": stamp(minute), "message": {"role": kind, "content": text}, "cwd": "/w"}
    asked = lambda minute, text: {"type": "queue-operation", "operation": "enqueue", "timestamp": stamp(minute), "content": text}
    head = dump(asked(0, "ilk"), said("m1", 0, "ilk"), said("m2", 1, "cevap " + "x" * 900, "assistant"), {"type": "system", "uuid": "m3", "timestamp": stamp(1)}, {"type": "cost-state", "n": 1})
    tail = dump(asked(5, secret), {"type": "api-request-route", "route": "x"}, said("m4", 5, secret), said("m5", 6, "olmaz " + "y" * 700, "assistant"), {"type": "last-prompt", "lastPrompt": secret},
                said("m6", 7, [{"type": "text", "text": "[Request interrupted by user]"}]))
    child = head + dump(said("n1", 11, "düzgün mesaj"))
    edge = {"id": "g1", "parent": S1, "child": S2, "at": clock(10), "cwd": "/w", "forkPoint": "m2"}

    def make(mac, parent, kid, uuid, edges, body, after):
        mac.write(mac.transcript(demo(mac), parent), body)
        mac.write(mac.transcript(demo(mac), kid), after)
        mac.record(uuid, cliSessionId=kid, priorCliSessionIds=[parent], cwd=mac.home + "/Projects/demo", title="Geri sarılan", titleSource="auto", lastActivityAt=100, completedTurns=1, rewindEdges=edges)

    make(a, S1, S2, U1, [edge], head + tail, child)
    start(a, S3, U3, title="Başka")
    a.sync()
    b.sync()
    path = f"projects/_home-Projects-demo/{S1}.jsonl"
    needle = json.dumps(secret, ensure_ascii=False)[1:-1].encode()
    local = lambda mac, session=S1: mac.transcript(demo(mac), session).read_bytes()
    check(needle in local(b) and needle in content(base, path), "silmeden önce mesaj öteki Mac'te ve GitHub'da olmalı")
    listed = a.cli("rewinds", f"local_{U1}").strip().split("\t")
    check(listed[2] == "ready" and int(listed[3]) == len(head) and int(listed[4]) == len(tail) and listed[5] == "1" and listed[6] == "-",
          f"kesilecek yer mesajın kuyruk satırından başlamalı (arada iç satır olsa da), kalan bölüm sayılmamalı: {listed}")
    check(a.sync()["pushes"] == 0 and local(a) == head + tail, "istenmeden hiçbir geri sarma kesilmemeli")
    a.cli("cut", f"local_{U1}", "g1")
    check(local(a) == head + tail, "kesme yalnız eşitlemede yapılmalı")
    report = a.sync()
    check(local(a) == head and content(base, path) == head and report["cuts"] == 1, f"mesaj buradan ve GitHub'ın son hâlinden kalkmalı, öncesi kalmalı: {len(local(a))} {len(content(base, path))}")
    check(local(a, S2) == child and content(base, f"projects/_home-Projects-demo/{S2}.jsonl") == child, "şimdiki konuşma değişmemeli")
    marker = content(base, f"purged/cut/{S1}")
    check(marker and needle not in marker, "öteki Mac'ler için işaret gitmeli, içinde mesaj yazmamalı")
    check(not any(needle in blob(base, name) for name in tree(base)), "GitHub'ın son hâlinde mesaj hiçbir dosyada kalmamalı")
    b.live.mkdir(parents=True, exist_ok=True)
    (b.live / "1.json").write_text(json.dumps({"pid": os.getpid(), "sessionId": S1, "status": "busy"}))
    report = b.sync()
    check(local(b) == head + tail and report["cutsWaiting"] == 1 and content(base, path) == head, f"açık oturumun dökümü kesilmemeli, mesaj GitHub'a geri gitmemeli: {report['cutsWaiting']}")
    (b.live / "1.json").unlink()
    b.write(b.state / "trash" / "eski" / f"{S1}.jsonl", head + tail)
    report = b.sync()
    check(local(b) == head and report["cuts"] == 1 and report["cutsWaiting"] == 0 and report["forks"] == [] and not report["problems"], f"öteki Mac işareti görünce kendi kopyasını kesmeli: {report}")
    check((b.state / "trash" / "eski" / f"{S1}.jsonl").read_bytes() == head, "uygulamanın sakladığı eski sürümde de kalmamalı")
    quiet(a, b)
    check(a.cli("rewinds", f"local_{U1}").split("\t")[2] == "nothing" and not (a.state / "cut-requests.json").exists(), "silinen geri sarma yeniden sunulmamalı, istek kalmamalı")
    b.append(b.transcript(demo(b), S1), tail)
    b.sync()
    check(local(b) == head and content(base, path) == head, "mesaj eski kopyayla geri gelirse yeniden kesilmeli")
    repo, work = base / "remote.git", base / "elle"
    subprocess.run(["git", "clone", "-q", str(repo), str(work)], check=True)
    part = work / path / f"{len(parts_of(base, path)):06d}-{len(tail)}-Mac-B"
    part.write_bytes(tail)
    subprocess.run(["git", "-C", str(work), "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(work), "-c", "user.name=Mac-B", "-c", "user.email=x@y", "commit", "-qm", "eski sürüm"], check=True)
    subprocess.run(["git", "-C", str(work), "push", "-q", "origin", "main"], check=True)
    check(needle in content(base, path), "eski sürümün geri gönderdiği durum kurulmalı")
    a.sync()
    a.sync()
    check(local(a) == head and content(base, path) == head, "eski sürüm mesajı GitHub'a geri gönderirse yeniden kalkmalı")
    b.sync()
    more = dump(asked(30, "eski dökümde devam"), said("k1", 30, "eski dökümde devam"), said("k2", 31, "tamam", "assistant"))
    b.append(b.transcript(demo(b), S1), more)
    b.sync()
    a.sync()
    check(local(a) == local(b) == content(base, path) == head + more, "kesilen dökümde sonradan yazılan mesaj silinmemeli, öteki Mac'e gitmeli")
    quiet(a, b)
    two = dict(edge, id="g2", parent=S4, child=S5)
    make(a, S4, S5, U2, [two], head + tail, child)
    a.sync()
    b.sync()
    a.cli("cut", f"local_{U2}", "g2")
    late = dump(said("z1", 40, "geri sarmadan sonra"))
    a.append(a.transcript(demo(a), S4), late)
    report = a.sync(expect=None)
    check(local(a, S4) == head + tail + late and any("sürmüş" in problem for problem in report["problems"]) and not parts_of(base, f"purged/cut/{S4}"),
          f"istekten sonra süren konuşma kesilmemeli, söylenmeli: {report['problems']}")
    check(a.cli("rewinds", f"local_{U2}").split("\t")[2] == "continued", "devam edilmiş geri sarma silinmeye sunulmamalı")
    check("bulunamadı" in a.cli("cut", f"local_{U2}", "g2", expect=1) and a.sync()["problems"] == [], "devam edilmiş geri sarma kesilmemeli, istek bir kez denenmeli")
    print("E46 geri sarılan mesaj: istenince her Mac'ten ve GitHub'ın son hâlinden kalkar, öncesi ve şimdiki konuşma kalır: tamam")


def versions(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="Bir")
    a.sync()
    mine = json.loads(content(base, "desktop/macs/Mac-A.json"))
    check(mine["host"] == "Mac-A" and mine["version"] and mine["built"] and mine["system"], f"Mac'in sürümü GitHub'a gitmeli: {mine}")
    check(a.sync()["pushes"] == 0, "değişmeyen sürüm yeniden gönderilmemeli")
    b.sync()
    known = lambda mac: {item["host"] for path in mac.state.glob("macs-*.json") for item in json.loads(path.read_text())}
    check(known(b) == {"Mac-A", "Mac-B"} and known(a) == {"Mac-A"}, f"öteki Mac'in sürümü burada görünmeli: {known(b)}")
    a.sync()
    check(known(a) == {"Mac-A", "Mac-B"} and len(parts_of(base, "desktop/macs/Mac-A.json")) == 1, f"ilk Mac de ötekini görmeli: {known(a)}")
    quiet(a, b)
    print("E47 her Mac'in uygulama sürümü GitHub'da durur, yalnız değişince yazılır: tamam")


def family_pin(base):
    a, = fresh(base, "MacA")
    family(a)
    start(a, S4, U4, title="İkinci alt", spawnedFrom={"sessionId": f"local_{U3}", "sideSession": True})
    pinned = lambda: {session for session, row in a.rows().items() if row["pinned"]}
    check(pinned() == set(), f"pinsiz ailede kimse pinli görünmemeli: {pinned()}")
    a.rewrite(U2, isStarred=True)
    check(pinned() == {S2, S3, S4}, f"alt oturum pinliyse üstü ve öteki alt oturumlar da pinli sayılmalı, başka aile sayılmamalı: {pinned()}")
    inherited = lambda: {session for session, row in a.rows().items() if row["pinnedFromParent"]}
    check(inherited() == {S4}, f"pini altındaki oturumdan gelen üst renkli kalmalı, yalnız üstünden dolayı pinli olan ayrılmalı: {inherited()}")
    start(a, S5, U5, title="Altın altı", spawnedFrom={"sessionId": f"local_{U2}", "sideSession": True})
    a.rewrite(U2, isStarred=False)
    a.rewrite(U5, isStarred=True)
    check(pinned() == {S2, S3, S4, S5} and inherited() == {S4}, f"pin en alttan gelince aradaki ve üstteki renkli kalmalı: {inherited()}")
    a.rewrite(U5, isStarred=False)
    a.rewrite(U3, isStarred=True)
    check(pinned() == {S2, S3, S4, S5}, f"üst oturum pinliyse bütün alt oturumlar pinli sayılmalı: {pinned()}")
    check(inherited() == {S2, S4, S5}, f"üst oturumu pinli diye pinli olanların hepsi ayrılmalı, üstün kendisi ayrılmamalı: {inherited()}")
    a.sync()
    check(not a.read_record(U2).get("isStarred") and not a.read_record(U4).get("isStarred"), "aileden gelen pin kayıtlara yazılmamalı")
    print("E48 pin ailede ortak sayılır, kayıtlara yazılmaz: tamam")


def contained(base):
    a, b = fresh(base, "MacA", "MacB")
    sid = lambda n: f"abababab-0000-4000-8000-{n:012d}"
    uid = lambda n: f"efefefef-0000-4000-8000-{n:012d}"
    dump = lambda *items: "".join(json.dumps(item, ensure_ascii=False, separators=(",", ":")) + "\n" for item in items).encode()
    stamp = lambda n: f"2026-12-05T10:{n:02d}:00.000Z"
    said = lambda uuid, n, text, kind="user", **more: {"parentUuid": None, "type": kind, "uuid": uuid, "timestamp": stamp(n), "message": {"role": kind, "content": text, **more}}
    blocks = lambda text: [{"type": "text", "text": text}]
    talk = [said("m1", 1, "ilk soru"), said("m2", 2, blocks("ilk cevap"), "assistant"), said("m3", 3, "ikinci soru"), said("m4", 4, blocks("ikinci cevap"), "assistant"),
            said("m5", 5, "üçüncü soru"), said("m6", 6, blocks("üçüncü cevap"), "assistant")]
    notice = "<task-notification>\n<task-id>x</task-id>\n</task-notification>"
    reminder = "<system-reminder>\n## The user forked this session\n</system-reminder>"
    quiet_tail = [said("q1", 30, blocks("No response requested."), "assistant", model="<synthetic>"), said("q2", 31, notice), said("q3", 32, blocks(reminder)),
                  said("q4", 33, blocks("[Request interrupted by user]")), {"type": "queue-operation", "operation": "enqueue", "timestamp": stamp(34), "content": notice},
                  {"type": "attachment", "uuid": "q5", "timestamp": stamp(35), "attachment": {"type": "queued_command", "prompt": notice, "commandMode": "task-notification"}},
                  {"type": "attachment", "uuid": "q6", "timestamp": stamp(36), "attachment": {"type": "date", "date": "x"}}, {"type": "cost-state", "n": 1}]
    count = [0]

    def make(title, body, created=1000, prior=(), **fields):
        count[0] += 1
        n = count[0]
        if body is not None:
            a.write(a.transcript(demo(a), sid(n)), body)
        a.record(uid(n), cliSessionId=sid(n), priorCliSessionIds=list(prior), cwd=a.home + "/Projects/demo", title=title, titleSource="auto", lastActivityAt=1000 - n, createdAt=created, completedTurns=1, **fields)
        return sid(n)

    def look(mac=a):
        mac.cli("contained")
        return mac.rows()

    main_ = make("Asıl", dump(*talk))
    loose = make("Kopuk, tamamı asılda", dump(*talk[:4], *quiet_tail), created=2000)
    own = make("Kendi sorusu var", dump(*talk[:4], said("y1", 20, "yalnız burada")), created=2000)
    mixed = make("Bildirimin yanında soru var", dump(*talk[:4], said("y2", 20, blocks(reminder + "\nyalnız burada sorulan"))), created=2000)
    between = make("Araya yazılan var", dump(*talk[:4], {"type": "attachment", "uuid": "y3", "timestamp": stamp(20), "attachment": {"type": "queued_command", "prompt": "araya yazdım", "commandMode": "prompt"}}), created=2000)
    waiting = make("Sırada kalan var", dump(*talk[:4], {"type": "queue-operation", "operation": "enqueue", "timestamp": stamp(20), "content": "gönderilmeden kalan"}), created=2000)
    picture = make("Yalnız görsel atılmış", dump(*talk[:4], said("y4", 20, [{"type": "image", "source": {"data": "x"}}])), created=2000)
    unended = make("Son satırı yarım dosya", dump(*talk[:4], said("y5", 20, "sonu satırsız"))[:-1], created=2000)
    broken = make("Okunmayan satır var", dump(*talk[:4]) + b'{"type":"user","uuid":"y6","mess\n', created=2000)
    missing = make("Önceki dökümü yok", dump(*talk[:4]), created=2000, prior=[sid(900)])
    child = make("Bağlı, tamamı üstünde", dump(*talk[:2]), created=2000, spawnedFrom={"sessionId": f"local_{uid(1)}", "sideSession": True})
    cut = make("Ayrılmış, tamamı asılda", dump(*talk[:3]), created=2000, spawnedFrom={"sessionId": f"local_{uid(77)}", "userFork": True}, lineageDetached=True)
    twin = [said(f"t{n}", n, f"ikiz {n}") for n in range(1, 4)]
    newer = make("İkiz, sonradan açılan", dump(*twin), created=5000)
    older = make("İkiz, önce açılan", dump(*twin), created=4000)
    pair = [said(f"p{n}", n, f"öteki ikiz {n}") for n in range(1, 4)]
    elder = make("Öteki ikiz, önce açılan", dump(*pair), created=4000)
    later = make("Öteki ikiz, sonradan açılan", dump(*pair), created=5000)
    grown = [said(f"g{n}", n, f"büyüyen {n}") for n in range(1, 6)]
    short = make("Devamı alt oturumda", dump(*grown[:3]), created=100)
    long = make("Üstünden uzun alt oturum", dump(*grown), created=200, spawnedFrom={"sessionId": f"local_{uid(count[0])}", "userFork": True})
    empty = make("Mesajsız", dump({"type": "cost-state", "n": 1}), created=2000)
    untouched = lambda mac: not (mac.state / "messages.json").exists() and not list(mac.state.glob("containment*"))
    rows = a.rows()
    check(all(not row["inParent"] and not row["adopted"] for row in rows.values()) and untouched(a), "karşılaştırma istenmeden yapılmamalı")
    rows = look()
    under = lambda row_id: rows[row_id].get("parent")
    check(under(loose) == main_ and rows[loose]["inParent"] and rows[loose]["adopted"], f"kopuk oturumun bütün mesajları başka oturumdaysa onun altına girmeli, işaretlenmeli: {rows[loose]}")
    for row_id in (own, mixed, between, waiting, picture, unended, broken, missing, empty):
        check(under(row_id) is None and not rows[row_id]["inParent"], f"yalnız kendisinde olan ya da okunamayan bir şey varsa bağlanmamalı, işaretlenmemeli: {rows[row_id]['title']}")
        check(a.cli("holding", row_id).strip() == "yalnız", f"silme onayı da başka yerde tamamı var dememeli: {rows[row_id]['title']}")
    check(under(child) == main_ and rows[child]["inParent"] and not rows[child]["adopted"], "zaten alt oturum olan da işaretlenmeli")
    check(under(cut) == main_ and rows[cut]["inParent"] and rows[cut]["adopted"], "üstünden ayrılmış oturum da içinde olduğu oturuma bağlanmalı")
    check(under(older) is None and under(newer) == older and rows[newer]["inParent"] and not rows[older]["inParent"], "birebir aynı iki oturumda önce açılan üstte kalmalı, yalnız öteki işaretlenmeli")
    check(under(elder) is None and under(later) == elder and rows[later]["inParent"] and not rows[elder]["inParent"], "kayıt sırası ters olsa da önce açılan ikiz üstte kalmalı")
    check(under(short) is None and under(long) == short and not rows[long]["inParent"] and not rows[short]["inParent"], "devamı alt oturumunda olan üst oturum kendi altına girmemeli")
    check(not rows[main_]["inParent"] and under(main_) is None, "en geniş oturum üstte kalmalı")
    check("spawnedFrom" not in a.read_record(uid(2)) and "displayParentSessionId" not in a.read_record(uid(2)), "bağlama yalnız tabloda olmalı, Claude'un kaydına yazılmamalı")
    check(a.cli("holding", loose).split("\t")[:2] == ["içinde", "Asıl"] and a.cli("holding", loose).strip().endswith("\t0"), "silmeden önce hangi oturumda olduğu söylenmeli")
    check(a.cli("holding", own).strip() == "yalnız" and a.cli("holding", main_).strip() == "yalnız", "başka yerde tamamı olmayan oturum için uyarılmalı")
    a.write(a.projects / demo(a) / loose / "subagents" / "agent-1.jsonl", b"alt ajan")
    a.write(a.projects / demo(a) / loose / "custom-title.json", b"{}")
    a.write(a.history / loose / "f@v1", b"yedek")
    a.write(a.history / main_ / "g@v7", b"yedek")
    check(a.cli("holding", loose).strip().endswith("\t1"), f"yalnız onda kalan yan dosya sayılmalı, üstte aynı içerikte olan sayılmamalı: {a.cli('holding', loose)}")
    marked = lambda: under(loose) == main_ and rows[loose]["inParent"]
    plain = lambda: under(loose) is None and not rows[loose]["inParent"]
    a.append(a.transcript(demo(a), loose), dump(said("z1", 40, "sonradan yazılan")))
    rows = a.rows()
    check(plain(), "kopuk oturuma yeni mesaj yazılınca işaret ve bağ yeniden karşılaştırmadan kalkmalı")
    rows = look()
    check(plain(), "yeniden karşılaştırınca da yalnız onda olan mesaj yüzünden işaretlenmemeli")
    a.append(a.transcript(demo(a), main_), dump(said("z1", 40, "sonradan yazılan")))
    rows = a.rows()
    check(plain(), "karşılaştırılmadan işaret gelmemeli")
    rows = look()
    check(marked(), "o mesaj asıl oturuma da gelince yeniden bağlanmalı")
    whole = dump(*talk, said("z1", 40, "sonradan yazılan"), said("z2", 41, "asılda devam"))
    a.write(a.transcript(demo(a), main_), whole)
    rows = a.rows()
    check(marked(), "asıl oturum uzayınca işaret kalmalı")
    a.write(a.transcript(demo(a), main_), dump(*talk[:3]))
    rows = a.rows()
    check(plain(), "asıl oturumun dökümü kısalınca işaret yeniden karşılaştırmadan kalkmalı")
    a.write(a.transcript(demo(a), main_), whole)
    a.write(a.transcript(demo(a), sid(901)), dump(*talk[:2], said("z3", 42, "yeni dökümde")))
    a.rewrite(uid(2), cliSessionId=sid(901), priorCliSessionIds=[loose])
    rows = a.rows()
    check(not rows[sid(901)]["inParent"] and under(sid(901)) is None, "kopuk oturum yeni dökümle sürünce işaret kalkmalı")
    a.rewrite(uid(2), cliSessionId=loose, priorCliSessionIds=[])
    a.rewrite(uid(1), cliSessionId=sid(901))
    rows = a.rows()
    check(not rows[loose]["inParent"] and not rows[loose]["adopted"], "asıl oturumun kaydı o dökümü göstermiyorsa işaret kalkmalı")
    a.rewrite(uid(1), cliSessionId=main_)
    a.transcript(demo(a), sid(901)).unlink()
    rows = a.rows()
    check(marked(), "her şey eski hâline dönünce işaret geri gelmeli")
    a.write(a.transcript(demo(a), main_), dump(*[said(f"w{n}", n, "başka " * 40) for n in range(1, 40)]))
    rows = look()
    check(under(loose) is None and not rows[loose]["inParent"], "asıl oturumun dökümü değişip mesajlar ondan çıkınca işaret kalkmalı")
    check(under(cut) not in (None, main_) and rows[cut]["inParent"], "asıl oturumdan çıkan mesajlar başka oturumda da varsa ona bağlanmalı")
    a.write(a.transcript(demo(a), main_), dump(*talk, said("z1", 40, "sonradan yazılan")))
    a.sync()
    b.sync()
    rows = b.rows()
    check(plain() and untouched(b), "eşitleme karşılaştırma başlatmamalı, işaret öteki Mac'e kendiliğinden gitmemeli")
    rows = look(b)
    check(marked(), "öteki Mac de aynı sonucu bulmalı")
    for account in (ACCOUNT,):
        a.assign(loose, account, "off")
    a.sync()
    rows = look()
    check(under(loose) == main_ and rows[loose]["inParent"] and rows[loose]["on"] == [], "silinen oturum da işaretli kalmalı")
    a.cli("purge", loose, "all")
    a.sync()
    b.sync()
    for mac in (a, b):
        check(mac.transcript(demo(mac), main_).read_bytes() == dump(*talk, said("z1", 40, "sonradan yazılan")) and not mac.transcript(demo(mac), loose).exists(), "tekrar eden oturum silinince asıl oturum olduğu gibi kalmalı")
    check(content(base, f"projects/_home-Projects-demo/{main_}.jsonl") == a.transcript(demo(a), main_).read_bytes(), "asıl oturum GitHub'da da kalmalı")
    rows = look()
    check(loose not in rows and main_ in rows, "silinen tekrar tabloda kalmamalı")
    print("E49 tamamı başka oturumda olan oturum onun altına girer ve işaretlenir; yalnız kendisinde bir şey varsa işaretlenmez: tamam")


def context_use(base):
    a, = fresh(base, "MacA")
    sid = lambda n: f"abababab-0000-4000-8000-{n:012d}"
    uid = lambda n: f"efefefef-0000-4000-8000-{n:012d}"
    dump = lambda *items: "".join(json.dumps(item, ensure_ascii=False, separators=(",", ":")) + "\n" for item in items).encode()
    parts = lambda tokens: {"input_tokens": 4, "cache_creation_input_tokens": 100, "cache_read_input_tokens": tokens - 204, "output_tokens": 100}
    empty = {"input_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0, "output_tokens": 0}

    def answer(tokens, model="claude-opus-5-5", usage=None, **more):
        return {"parentUuid": None, "type": "assistant", "uuid": f"a{tokens}", "timestamp": "2026-12-05T10:00:00.000Z",
                "message": {"role": "assistant", "model": model, "content": [{"type": "text", "text": "x"}], "usage": usage or parts(tokens)}, **more}

    boundary = lambda post: {"type": "system", "subtype": "compact_boundary", "uuid": f"c{post}", "timestamp": "2026-12-05T11:00:00.000Z", "compactMetadata": {"preTokens": 900000, "postTokens": post}}
    noise = [{"type": "user", "uuid": "u1", "message": {"role": "user", "content": json.dumps(answer(5)) + json.dumps(boundary(7), separators=(",", ":")) + "y" * 3_000_000}},
             {"type": "cost-state", "n": 1}]
    count = [0]

    def said(body, expected, why, prior=()):
        count[0] += 1
        n = count[0]
        a.write(a.transcript(demo(a), sid(n)), body)
        a.record(uid(n), cliSessionId=sid(n), priorCliSessionIds=list(prior), cwd=a.home + "/Projects/demo", title=f"Doluluk {n}", lastActivityAt=100, completedTurns=1)
        found = a.cli("context", sid(n)).strip().split("\t")
        check(found == expected, f"{why}: {found}, beklenen {expected}")
        return sid(n)

    plain = ["650000", "1000000", "65", "0", "-", "claude-opus-5-5"]
    old = said(dump(answer(300000), answer(650000)), plain, "son yanıttaki tokenler sayılmalı")
    said(dump(answer(650000), *noise), plain, "son yanıttan sonraki uzun satırlar ve içlerindeki benzer yazılar yanıltmamalı")
    said(dump(answer(650000), answer(9, "<synthetic>", empty), answer(5000, isSidechain=True)), plain, "boş yanıt ve alt ajan yanıtı sayılmamalı")
    said(dump(answer(650000), answer(0, usage=empty)), plain, "sayacı sıfır yazılmış yanıt atlanmalı")
    said(dump(answer(0, usage={**empty, "iterations": [{**parts(650000), "type": "message"}]})), plain, "üst sayaç sıfırsa adımların sayacı okunmalı")
    said(dump(answer(900000), boundary(18000)), ["18000", "1000000", "2", "1", "sıkıştırıldı", "claude-opus-5-5"], "sıkıştırmadan sonra yanıt yoksa sıkıştırılmış boyut yazmalı")
    said(dump(answer(900000), boundary(18000), answer(880000), boundary(20000), answer(40000)), ["40000", "1000000", "4", "2", "-", "claude-opus-5-5"], "sıkıştırmadan sonraki yanıt geçmeli, sıkıştırmalar sayılmalı")
    said(dump(answer(100000, "claude-haiku-4-5-20251001")), ["100000", "200000", "50", "0", "-", "claude-haiku-4-5-20251001"], "sınırı küçük model kendi sınırına oranlanmalı")
    said(dump(answer(100000, "claude-yeni-9")), ["100000", "-", "-", "0", "-", "claude-yeni-9"], "sınırı bilinmeyen modelde yüzde uydurulmamalı")
    said(dump(answer(100000, "claude-yeni-9[1m]")), ["100000", "1000000", "10", "0", "-", "claude-yeni-9[1m]"], "adında 1m yazan modelin sınırı bilinmeli")
    said(dump(answer(500000, "claude-haiku-4-5")), ["500000", "-", "-", "0", "-", "claude-haiku-4-5"], "bildiğimiz sınırı aşan değerde yüzde yazılmamalı")
    said(dump(answer(20000)), ["20000", "1000000", "2", "0", "-", "claude-opus-5-5"], "önceki döküm değil şimdiki sayılmalı", prior=[sid(900)])
    a.write(a.transcript(demo(a), sid(900)), dump(answer(990000)))
    check(a.cli("context", sid(count[0])).startswith("20000\t"), "önceki dökümün doluluğu şimdikine karışmamalı")
    said(dump({"type": "user", "uuid": "u", "message": {"role": "user", "content": "selam"}}), ["bilinmiyor"], "yanıtı olmayan oturumda doluluk yazılmamalı")
    a.transcript(demo(a), old).unlink()
    check(a.cli("context", old).strip() == "bilinmiyor", "dökümü olmayan oturumda doluluk yazılmamalı")
    print("E50 context doluluğu son yanıttan okunur, bilinmeyen sınırda yüzde uydurulmaz: tamam")


def archived_section(base):
    a, = fresh(base, "MacA")
    count = [0]

    def pair(older, newer, closed=()):
        count[0] += 1
        ids = []
        for offset, (fields, activity) in enumerate(((older, 100), (newer, 900))):
            number = count[0] * 10 + offset
            session, uuid = f"abababab-0000-4000-8000-{number:012d}", f"efefefef-0000-4000-8000-{number:012d}"
            a.write(a.transcript(demo(a), session), lines(f"bolum-{number}", 3))
            a.record(uuid, cliSessionId=session, priorCliSessionIds=ids[:1], cwd=a.home + "/Projects/demo", title=f"Bölüm {number}", lastActivityAt=activity, completedTurns=1, **fields)
            if offset in closed:
                target = a.parked() / f"local_{uuid}.json"
                a.write(target, (a.records / f"local_{uuid}.json").read_bytes())
                (a.records / f"local_{uuid}.json").unlink()
            ids.append(session)
        found = [row for row in a.rows().values() if set(ids) <= set(row["transcripts"])]
        check(len(found) == 1, f"iki bölüm tek satır olmalı: {len(found)}")
        return found[0]["archived"]

    off, on = {"isArchived": False}, {"isArchived": True}
    check(pair(on, off) is False, "eski bölümü arşivli, devamı aktif olan oturum aktif görünmeli")
    check(pair({**on, "archiveSetAtMs": 5000}, off) is False, "eski bölüm sonradan arşivlense de devamı aktifse oturum aktif görünmeli")
    check(pair(off, on) is True, "son bölümü arşivli olan oturum arşivli görünmeli")
    check(pair(on, on) is True and pair(off, off) is False, "iki bölümü aynı olan oturum öyle görünmeli")
    check(pair(on, off, closed=(1,)) is True, "devamı her hesapta kapalıysa açık olan bölümün durumu geçmeli")
    check(pair(on, off, closed=(0, 1)) is False, "ikisi de kapalıysa son bölümün durumu geçmeli")
    start(a, S1, U1, title="Hesaplarda farklı", isArchived=True, archiveSetAtMs=1000)
    put(a, U1, {**a.read_record(U1), "isArchived": False, "archiveSetAtMs": 2000})
    check(a.rows()[S1]["archived"] is False, "aynı oturumda hesaplar farklıysa sonra yapılan geçmeli")
    start(a, S2, U2, title="Hesaplarda farklı, zamansız", isArchived=True)
    put(a, U2, {**a.read_record(U2), "isArchived": False, "lastActivityAt": 500})
    check(a.rows()[S2]["archived"] is True, "aynı oturumda zaman yoksa arşivli olan geçmeli")
    print("E51 birden çok bölümü olan oturumun arşiv durumu son bölümünden okunur: tamam")


def many_moves(base):
    a, b = fresh(base, "MacA", "MacB")
    family(a)
    start(a, S4, U4, title="İkinci alt", spawnedFrom={"sessionId": f"local_{U3}", "sideSession": True})
    start(a, S5, U5, title="Tek başına")
    start(a, S6, U6, title="Dokunulmayacak")
    both_accounts(a, b)

    def state(mac=a):
        rows = mac.rows()
        return {name: ("silinen" if not rows[session]["on"] else "arşivli" if rows[session]["archived"] else "aktif")
                for name, session in (("S1", S1), ("S2", S2), ("S3", S3), ("S4", S4), ("S5", S5), ("S6", S6))}

    def move(expected, *arguments, **options):
        said = a.cli("move", *arguments, **options).strip()
        check(said == expected, f"gönderilenler doğru sayılmalı: {said}, beklenen {expected}")

    everyone = {name: "aktif" for name in ("S1", "S2", "S3", "S4", "S5", "S6")}
    check(state() == everyone and all(len(row["on"]) == 2 for row in a.rows().values()), f"başta hepsi iki hesapta açık olmalı: {state()}")
    move("2 oturum, 0 alt oturum gönderildi", "archived", S1, S5)
    check(state() == {**everyone, "S1": "arşivli", "S5": "arşivli"}, f"seçilenlerin hepsi arşivlenmeli, ötekilere dokunulmamalı: {state()}")
    check(all(a.read_record(uuid)["isArchived"] is True and second(a, uuid)["isArchived"] is True for uuid in (U1, U5)), "arşiv bütün hesaplardaki kayda yazılmalı")
    move("2 oturum, 2 alt oturum gönderildi", "deleted", S1, S3)
    check(state() == {"S1": "silinen", "S2": "silinen", "S3": "silinen", "S4": "silinen", "S5": "arşivli", "S6": "aktif"}, f"silinen üst oturumun alt oturumları da gitmeli: {state()}")
    move("2 oturum, 0 alt oturum gönderildi", "archived", S1, S2)
    check(state() == {"S1": "arşivli", "S2": "arşivli", "S3": "silinen", "S4": "silinen", "S5": "arşivli", "S6": "aktif"}, f"silinenler geri gelip arşivlenmeli, seçilmeyen üst ve kardeş kapalı kalmalı: {state()}")
    check(all(len(a.rows()[session]["on"]) == 2 for session in (S1, S2)), "geri gelen oturum silindiği bütün hesaplarda açılmalı")
    move("5 oturum, 0 alt oturum gönderildi", "active", S1, S2, S3, S4, S5, S6)
    check(state() == everyone and all(len(row["on"]) == 2 for row in a.rows().values()), f"karışık seçimin hepsi aktif olmalı, zaten aktif olan sayılmamalı: {state()}")
    move("2 oturum, 1 alt oturum gönderildi", "deleted", S3, S2)
    check(state() == {**everyone, "S2": "silinen", "S3": "silinen", "S4": "silinen"}, f"üst ve altı birlikte seçilince ikisi bir kez sayılmalı: {state()}")
    move("1 oturum, 2 alt oturum gönderildi", "archived", S3)
    check(state() == {**everyone, "S2": "arşivli", "S3": "arşivli", "S4": "arşivli"}, f"geri gelen üst oturumun silinmiş altları da onunla gitmeli: {state()}")
    a.cli("move", "active", S2, S3, S4)
    apart = second(a, U2)
    put(a, U2, {**{key: value for key, value in apart.items() if key not in ("spawnedFrom", "displayParentSessionId")}, "lineageDetached": True})
    move("1 oturum, 2 alt oturum gönderildi", "deleted", S3)
    check(a.rows()[S2]["on"] == [ACCOUNT2] and a.rows()[S4]["on"] == [], f"bir hesapta üstünden ayrılmış alt oturum o hesapta açık kalmalı: {a.rows()[S2]['on']}")
    move("1 oturum, 1 alt oturum gönderildi", "archived", S3)
    check(state()["S2"] == "aktif" and state()["S4"] == "arşivli", f"geri getirilen üst oturum, hâlâ açık olan alt oturumu arşivlememeli: {state()}")
    a.cli("move", "active", S3, S4)
    a.sync()
    b.sync()
    said = a.cli("move", "deleted", S5, S6, claude="open", expect=None)
    check(state()["S6"] == "aktif" or len(a.rows()[S6]["on"]) == 1, f"Claude açıkken açık hesaptan çıkarılmamalı: {state()} {said}")
    a.cli("move", "active", S5, S6)
    a.cli("move", "archived", S5, S6)
    a.sync()
    b.sync()
    check(state(b)["S5"] == state(b)["S6"] == "arşivli", f"toplu değişiklik öteki Mac'e gitmeli: {state(b)}")
    quiet(a, b)
    print("E52 birden çok oturum aktif, arşivlenen ve silinen arasında birlikte gönderilir: tamam")


def many_purged(base):
    a, b = fresh(base, "MacA", "MacB")
    dump = lambda *items: "".join(json.dumps(item, ensure_ascii=False, separators=(",", ":")) + "\n" for item in items).encode()
    said = lambda tag, n: {"parentUuid": None, "type": "user", "uuid": f"{tag}{n}", "timestamp": f"2026-12-05T10:{n:02d}:00.000Z", "message": {"role": "user", "content": f"{tag} soru {n}"}}

    def make(session, uuid, title, tag, count):
        start(a, session, uuid, title=title)
        a.write(a.transcript(demo(a), session), dump(*[said(tag, n) for n in range(1, count + 1)]))

    make(S1, U1, "En geniş", "m", 6)
    make(S2, U2, "Orta", "m", 4)
    make(S3, U3, "Küçük", "m", 2)
    make(S4, U4, "İkiz 1", "t", 3)
    make(S5, U5, "İkiz 2", "t", 3)
    ask = lambda *ids: [line.split("\t")[:2] for line in a.cli("holding", *ids).strip().split("\n")]
    check(ask(S2, S3) == [["içinde", "En geniş"], ["içinde", "En geniş"]], f"kopyaların aslı silinmiyorsa hepsi güvende sayılmalı: {ask(S2, S3)}")
    both = ask(S1, S2, S3)
    check(both[0] == ["yalnız"] and both[1][0] == both[2][0] == "birlikte siliniyor", f"kopyayla aslı birlikte siliniyorsa kopya güvende sayılmamalı: {both}")
    check(ask(S1, S3) == [["yalnız"], ["içinde", "Orta"]], f"silinmeyen başka bir kopya varsa o gösterilmeli: {ask(S1, S3)}")
    check([line[0] for line in ask(S4, S5)] == ["birlikte siliniyor"] * 2 and ask(S4)[0][0] == "içinde", f"birbirinin aynısı iki oturum birlikte silinirken uyarılmalı: {ask(S4, S5)}")
    a.sync()
    b.sync()
    a.cli("move", "deleted", S2, S3)
    for session in (S2, S3):
        a.cli("purge", session, "all")
    a.sync()
    b.sync()
    names = tree(base)
    for mac in (a, b):
        check(not mac.transcript(demo(mac), S2).exists() and not mac.transcript(demo(mac), S3).exists() and mac.transcript(demo(mac), S1).exists(), "seçilenler iki Mac'ten de silinmeli, asıl oturum kalmalı")
    check(not any((S2 in name or S3 in name) for name in names if not name.startswith("purged/")) and any(S1 in name for name in names), "seçilenler GitHub'ın son hâlinden de kalkmalı")
    print("E53 birden çok oturum birlikte kalıcı silinir; aslıyla birlikte silinen kopya güvende sayılmaz: tamam")


def hidden_account(base):
    a, b = fresh(base, "MacA", "MacB")
    start(a, S1, U1, title="İki hesapta")
    start(a, S2, U2, title="Yalnız gizlenecekte", isStarred=True)
    start(a, S3, U3, title="Yalnız kalanda")
    start(a, S4, U4, title="Gizlenecekte arşivli kalmış", isArchived=True)
    start(a, S5, U5, title="Her yerde kapalı")
    both_accounts(a, b)
    a.assign(S2, ACCOUNT, "off")
    a.assign(S3, ACCOUNT2, "off")
    for account in (ACCOUNT, ACCOUNT2):
        a.assign(S5, account, "off")
    a.write(a.transcript(demo(a), S6), lines("bas-6", 4))
    put(a, U6, {"sessionId": f"local_{U6}", "cliSessionId": S6, "cwd": a.home + "/Projects/demo", "title": "Hep gizlenecekte", "titleSource": "auto", "lastActivityAt": 100, "completedTurns": 1, "isArchived": False})
    a.sync()
    b.sync()
    query = base / "sorgu.json"
    query.write_text(json.dumps([{"shelf": shelf} for shelf in ("active", "archived", "deleted")]))

    def shelves(mac=a):
        data = json.loads(mac.cli("table", str(query)))
        return [sorted(row for section in result["sections"] for row in section["rows"]) for result in data["results"]], [account for account in (ACCOUNT, ACCOUNT2) if account in data["accounts"]]

    both = shelves()
    check(both == ([[S1, S2, S3, S6], [S4], [S5]], [ACCOUNT, ACCOUNT2]), f"başta sekmeler: {both}")
    files = claude_files(a)
    check("bulunamadı" not in a.cli("hide", ACCOUNT2, "on") and a.cli("hide", "olmayan", "on", expect=2) is not None, "gizleme yazılmalı, bozuk kimlik reddedilmeli")
    shown = shelves()
    check(shown[1] == [ACCOUNT], f"gizlenen hesap listelerden kalkmalı: {shown[1]}")
    check(shown[0] == [[S1, S3], [S4], [S2, S5, S6]], f"yalnız gizlenen hesapta açık olan Silinen'de görünmeli, ötekiler yerinde kalmalı: {shown[0]}")
    rows = a.rows()
    check(rows[S1]["on"] == [ACCOUNT] and rows[S1]["aside"] == [ACCOUNT2] and rows[S2]["on"] == [] and rows[S2]["aside"] == [ACCOUNT2], f"gizlenen hesabın kopyası ayrı tutulmalı: {rows[S1]['on']} {rows[S1]['aside']}")
    check(rows[S2]["title"] == "Yalnız gizlenecekte", "yalnız gizlenen hesapta olan oturumun adı kaybolmamalı")
    after = claude_files(a)
    touched = [path for path in set(files) | set(after) if files.get(path) != after.get(path)]
    check(all(path.startswith(str(a.state)) for path in touched), f"gizlemek Claude'un hiçbir dosyasını değiştirmemeli: {touched}")
    check("gizli" in a.cli("accounts"), "hesap listesinde gizli yazmalı")
    a.sync()
    mark = json.loads(content(base, f"desktop/accounts/{ACCOUNT2}.json"))
    check(mark["hidden"] is True and a.sync()["pushes"] == 0, "gizleme GitHub'a gitmeli, değişmeyince yeniden gitmemeli")
    check(shelves(b)[1] != [ACCOUNT], "öteki Mac eşitlemeden gizlememeli")
    b.sync()
    check(shelves(b) == shown, f"öteki Mac'te de gizlenmeli: {shelves(b)}")
    a.append(a.transcript(demo(a), S2), lines("gizliyken", 2, day=9))
    a.sync()
    b.sync()
    check(b.transcript(demo(b), S2).read_bytes() == a.transcript(demo(a), S2).read_bytes(), "gizli hesaptaki oturum eşitlenmeye devam etmeli")
    check(a.cli("move", "active", S6).strip().startswith("0 oturum"), "hangi hesapta açılacağı belli olmayan oturum kendiliğinden bir hesapta açılmamalı")
    a.assign(S2, ACCOUNT, "on")
    check(a.rows()[S2]["on"] == [ACCOUNT] and a.read_record(U2)["title"] == "Yalnız gizlenecekte", "gizli hesaptaki oturum görünen hesapta açılabilmeli")
    a.cli("hide", ACCOUNT2, "off")
    time.sleep(0.02)
    b.cli("hide", ACCOUNT2, "on")
    time.sleep(0.02)
    a.cli("hide", ACCOUNT2, "off")
    b.sync()
    a.sync()
    b.sync()
    check(len(shelves(a)[1]) == len(shelves(b)[1]) == 2, "iki Mac farklı seçtiyse sonra yapılan geçmeli, hesap geri gelmeli")
    check(a.rows()[S1]["aside"] == [] and sorted(a.rows()[S1]["on"]) == sorted([ACCOUNT, ACCOUNT2]), "yeniden gösterilince hesabın oturumları eskisi gibi görünmeli")
    a.cli("hide", ACCOUNT2, "on")
    a.sync()
    b.sync()
    a.cli("move", "deleted", S1)
    row = a.rows()[S1]
    check(row["on"] == [] and row["aside"] == [] and second(a, U1) is None, f"silinene gönderilen oturum gizli hesapta da kapanmalı: {row['on']} {row['aside']}")
    a.cli("move", "active", S1)
    check(a.rows()[S1]["on"] == [ACCOUNT] and second(a, U1) is None, "geri getirilince yalnız görünen hesapta açılmalı")
    a.assign(S2, ACCOUNT, "off")
    check(a.rows()[S2]["aside"] == [ACCOUNT2], "tek düğmeyle kapatmak gizli hesaba dokunmamalı")
    check("bulunamadı" not in a.cli("purge", S2, "disk"), "diskten silme yazılmalı")
    for mac in (a, b, a, b):
        mac.sync()
    check(not a.transcript(demo(a), S2).exists() and not b.transcript(demo(b), S2).exists(), "gizli hesapta açık kalmış oturum diskten silinince geri inmemeli")
    check(any(name.startswith(f"projects/_home-Projects-demo/{S2}.jsonl") for name in tree(base)), "diskten silinen oturum GitHub'da kalmalı")
    quiet(a, b)
    print("E54 gizlenen hesap listelerden kalkar, hiçbir şey silinmez, öteki Mac'e gider, geri gösterilir: tamam")


def fork_parent(base):
    a, b = fresh(base, "MacA", "MacB")
    gone = "dddddddd-0000-4000-8000-0000000000ff"
    spawned = {"sessionId": f"local_{gone}", "sideSession": True}
    start(a, S1, U1, title="Asıl", lastActivityAt=900)
    start(a, S2, U2, title="Asıl (Mac-B çatalı)", lastActivityAt=800, spawnedFrom=spawned, forkedFromSessionId=f"local_{U1}")
    start(a, S3, U3, title="Başlatanı yok, çatal değil", lastActivityAt=700, spawnedFrom=spawned)
    start(a, S4, U4, title="Kullanıcı ayırmış", lastActivityAt=600, spawnedFrom=spawned, forkedFromSessionId=f"local_{U1}", lineageDetached=True)
    start(a, S5, U5, title="Başlatanı listede", lastActivityAt=500, spawnedFrom={"sessionId": f"local_{U3}", "sideSession": True}, forkedFromSessionId=f"local_{U1}")
    start(a, S6, U6, title="Yalnız çatal bilgisi var", lastActivityAt=400, forkedFromSessionId=f"local_{U1}")
    moved, moved_id = "cccccccc-0000-4000-8000-000000000007", "dddddddd-0000-4000-8000-000000000007"
    start(a, moved, moved_id, title="Ayrılıp silinmiş bir oturumun altına taşınmış", lastActivityAt=300, spawnedFrom={"sessionId": f"local_{U3}", "sideSession": True},
          forkedFromSessionId=f"local_{U1}", lineageDetached=True, displayParentSessionId=f"local_{gone}")
    before = {path.name: path.read_bytes() for path in a.records.glob("local_*.json")}

    def verify(mac):
        rows = mac.rows()
        place = lambda session: (rows[session].get("parent"), rows[session]["depth"], rows[session]["fork"], rows[session]["orphan"])
        check(place(S2) == (S1, 1, True, False), f"başlatanı silinmiş çatal, çatallandığı oturumun altında görünmeli: {place(S2)}")
        check(place(S3) == (None, 0, False, True), f"çatal bilgisi olmayan, üstü listede olmayan oturum üst düzeyde ve işaretli kalmalı: {place(S3)}")
        check(place(S4) == (None, 0, False, False), f"kullanıcının ayırdığı oturum çatallandığı oturumun altına alınmamalı: {place(S4)}")
        check(place(S5) == (S3, 1, False, False), f"başlatanı listede olan oturum onun altında kalmalı: {place(S5)}")
        check(place(S6) == (None, 0, False, False), f"başlatanı hiç olmayan çatalın yeri değişmemeli: {place(S6)}")
        check(place(moved) == (None, 0, False, True), f"ayrılmış oturum, taşındığı yer listede yokken çatallandığı oturumun altına alınmamalı: {place(moved)}")
        check([row["id"] for row in rows.values() if row["depth"] == 0] == [S1, S3, S4, S6, moved] and list(rows)[1] == S2, f"alt oturum üstünün hemen altında sıralanmalı: {list(rows)}")

    verify(a)
    check({path.name: path.read_bytes() for path in a.records.glob("local_*.json")} == before, "tablo Claude'un kayıtlarına yazmamalı")
    a.sync()
    b.sync()
    verify(b)
    quiet(a, b)
    print("E55 başlatanı silinmiş çatal, Claude'daki gibi çatallandığı oturumun altında görünür: tamam")


def updates(base):
    a, = fresh(base, "MacA")
    newer = lambda candidate, current: a.cli("newer", candidate, current).strip() == "true"
    for candidate, current in (("0.1.10", "0.1.9"), ("0.2", "0.1.99"), ("1.0.0", "0.9.9"), ("0.1.1", "0.1")):
        check(newer(candidate, current) and not newer(current, candidate), f"{candidate}, {current} sürümünden yeni sayılmalı, tersi sayılmamalı")
    for same in (("0.1.4", "0.1.4"), ("0.1", "0.1.0"), ("bozuk", "0.0.0")):
        check(not newer(*same), f"yeni sayılmamalı: {same}")
    done = subprocess.run([str(BINARY), "--cli", "update", "install", "--root", str(a.root), "--home", a.home], capture_output=True, text=True,
                          env={**os.environ, "CGS_UPDATE_VERSION": "99.0.0", "CGS_UPDATE_URL": f"file://{base}/yok.dmg"})
    check(done.returncode != 0 and "Developer ID" in done.stderr + done.stdout, f"imzasız derleme kendini güncellememeli: {done.returncode} {done.stdout}{done.stderr}")
    check(not (a.state / "update").exists(), "imzasız derleme hiçbir şey indirmemeli")
    print("E56 güncelleme: sürüm karşılaştırması ve imzasız derlemenin reddi: tamam")


def english(base):
    os.environ["CGS_LANG"] = "en"
    turkish = lambda text: sorted(set(text) & set("çğışöüÇĞİŞÖÜ"))
    a, b = fresh(base, "MacA", "MacB")
    shown = subprocess.run([str(BINARY), "--cli"], capture_output=True, text=True).stdout
    check(shown.startswith("Usage:") and not turkish(shown), f"yardım metni İngilizce olmalı: {turkish(shown)}")
    start(a, S1, U1, title="Plan")
    a.sync()
    b.sync()
    a.append(a.transcript(demo(a), S1), lines("alfa", 3, day=9))
    b.append(b.transcript(demo(b), S1), lines("beta", 3, day=5))
    a.sync()
    done = run(b, "sync")
    check(done.returncode == 0 and not turkish(done.stdout + done.stderr), f"eşitleme çıktısında Türkçe kalmamalı: {done.stdout} {done.stderr}")
    check(f"Plan ({b.host} fork)" in done.stdout, f"çatalın adı İngilizce olmalı: {done.stdout}")
    done = run(b, "accounts")
    check(done.returncode == 0 and "2 sessions" in done.stdout and "oturum" not in done.stdout, f"hesap listesi İngilizce olmalı: {done.stdout} {done.stderr}")
    print("E57 İngilizce seçiliyken komut satırı ve çatalın adı İngilizce: tamam")


def old_copies(base):
    a, = fresh(base, "MacA")
    start(a, S1, U1)
    stamp = lambda days: time.strftime("%Y-%m-%d_%H%M%S", time.localtime(time.time() - days * 86400))
    old, recent = stamp(31), stamp(29)
    folders = [a.state / "trash", a.state / "trash" / "purged", a.state / "snapshots", a.state / "removed"]
    for folder in folders:
        for name in (old, recent, "2020-01-01", "notlarim"):
            a.write(folder / name / "dosya", b"x")
    loose, link = folders[0] / stamp(32), folders[2] / stamp(33)
    a.write(loose, b"x")
    link.symlink_to(folders[3])
    a.sync()
    check("kopyası: 3" in a.cli("copies"), "30 günden eski kopyalar sayılmalı")
    check(all((folder / old).exists() for folder in folders), "eşitleme ve sayma hiçbir kopyayı silmemeli")
    check("3 silindi, 0 silinemedi" in a.cli("copies", "delete"), "istenince eski kopyalar silinmeli")
    check(not any((folder / old).exists() for folder in folders[:3]), "30 günden eski güvenlik kopyaları silinmeli")
    check(all((folder / name).exists() for folder in folders for name in (recent, "2020-01-01", "notlarim")), "yenilere ve adı zaman damgası olmayanlara dokunulmamalı")
    check(loose.is_file() and link.is_symlink(), "zaman damgası adlı dosya ve kısayollara dokunulmamalı")
    check((folders[3] / old).exists(), "hesaplardan çıkarılan oturumların kayıtlarına dokunulmamalı")
    print("E58 eski güvenlik kopyaları yalnız istenince silinir: tamam")


def secrets(base):
    a, b = fresh(base, "MacA", "MacB")
    # Built here so that no line of this file looks like a real token.
    body = "aB3dE5fG7hJ9kL2mN4pQ6rS8tU1vW3xY5zA7bC9dE2fG4hJ6kM8nP"
    token = lambda prefix, size=36: "".join(prefix) + body[:size]
    say = lambda text: json.dumps({"type": "user", "message": {"role": "user", "content": text}, "timestamp": "2026-12-02T10:00:00.000Z"}).encode() + b"\n"
    start(a, S1, U1, title="Anahtarlı")
    start(a, S2, U2, title="Temiz")
    first = token(["gh", "p_"])
    a.append(a.transcript(demo(a), S1), say("anahtar:\n" + first + "\nbunu kullan"))
    a.append(a.transcript(demo(a), S2), say(" ".join(["gh" + "p_" + "x" * 36, "AKIA" + "IOSFODNN7EXAMPLE", "sk-" + "ant-...", "Zm9v" + "AKIA" + "Q3EGR7TZJ2WX5NBV", "glp" + "at-kisa"])))
    report = a.sync(expect=1)
    check([(h["session"], h["title"], h["kinds"]) for h in report["secrets"]] == [(S1, "Anahtarlı", ["GitHub"])], f"yalnız anahtarlı oturum bekletilmeli: {report['secrets']}")
    names = tree(base)
    check(not any(S1 in n or f"desktop/{ACCOUNT}/{ORGANIZATION}/local_{U1}" in n for n in names) and any(S2 in n for n in names), "anahtarlı oturumun dökümü ve kaydı gitmemeli, öteki gitmeli")
    check(not report["problems"], f"bekletme sorun sayılmamalı: {report['problems']}")
    for path in a.state.iterdir():
        check(not path.is_file() or first.encode() not in path.read_bytes(), f"anahtar uygulamanın dosyalarına yazılmamalı: {path.name}")
    check("Anahtarlı" in a.cli("sync", expect=1), "bekletilen oturum komut satırında yazmalı")
    a.cli("allow-secrets", S2, expect=1)
    a.cli("allow-secrets", S1)
    a.sync()
    b.sync()
    check(b.transcript(demo(b), S1).read_bytes() == a.transcript(demo(a), S1).read_bytes(), "izin verilince oturum gitmeli")
    a.append(a.transcript(demo(a), S1), say("yine " + first))
    a.sync()

    before = tree(base)
    kinds = {"GitHub": token(["github", "_pat_"], 53) + "_" + body[:10], "GitLab": token(["glp", "at-"], 20), "Anthropic": token(["sk-", "ant-"], 48),
             "OpenAI": token(["sk-", "proj-"], 48), "Stripe": token(["sk_", "live_"], 24), "AWS": "AK" + "IA" + "Q3EGR7TZJ2WX5NBV", "Slack": token(["xo", "xb-"], 30),
             "npm": token(["np", "m_"]), "SSH/TLS": "-----BEGIN " + "OPENSSH PRIVATE KEY-----\n" + body + "\n" + body[::-1] + "\n-----END OPENSSH PRIVATE KEY-----"}
    a.write(a.projects / demo(a) / S2 / "tool-results" / "cikti.txt", "\n".join(kinds.values()).encode())
    a.append(a.transcript(demo(a), S1), lines("temiz", 1, day=3))
    report = a.sync(expect=1)
    check([h["session"] for h in report["secrets"]] == [S2] and report["secrets"][0]["kinds"] == sorted(kinds), f"her tür tanınmalı, yan dosyalara da bakılmalı: {report['secrets']}")
    check(sorted(n for n in tree(base) if S2 in n) == sorted(n for n in before if S2 in n), "bekletilen oturumun repodaki hâli olduğu gibi kalmalı")
    (a.projects / demo(a) / S2 / "tool-results" / "cikti.txt").write_text("temiz")
    check(a.sync()["secrets"] == [], "anahtar dosyadan silinince oturum kendiliğinden gitmeli")

    side = a.projects / demo(a) / S2 / "tool-results"
    a.write(side / "kisa.txt", ("-----BEGIN " + "PRIVATE KEY-----\n" + "MC4CAQAwBQYDK2VwBCIEI" + body[:43] + "\n-----END PRIVATE KEY-----").encode())
    check([h["kinds"] for h in a.sync(expect=1)["secrets"]] == [["SSH/TLS"]], "64 karakterlik Ed25519 anahtarı da tanınmalı")
    (side / "kisa.txt").unlink()
    second = token(["gh", "o_"])
    a.write(side / "yarim.txt", second[:20].encode())
    check(a.sync()["secrets"] == [], "yarım anahtar bekletilmemeli")
    a.append(side / "yarim.txt", second[20:].encode())
    check([h["kinds"] for h in a.sync(expect=1)["secrets"]] == [["GitHub"]], "iki eşitlemede tamamlanan anahtar da tanınmalı")
    (side / "yarim.txt").unlink()
    a.rewrite(U2, promptAppendSnapshot=second)
    check([h["session"] for h in a.sync(expect=1)["secrets"]] == [S2], "hesaba özel alandaki anahtar da oturumunu bekletmeli")
    a.rewrite(U2, drop=("promptAppendSnapshot",))
    start(a, S3, U3, title="ad " + second, priorCliSessionIds=[S4])
    a.write(a.transcript(demo(a), S4), lines("onceki", 3))
    report = a.sync(expect=1)
    check([(h["session"], h["title"]) for h in report["secrets"]] == [(S3, S3[:8])], f"adındaki anahtar gösterilmemeli: {[h['session'] for h in report['secrets']]}")
    check(not any(x in n for n in tree(base) if "/origins/" not in n for x in (S3, S4, U3)), "bekletilen oturumun önceki dökümleri de gitmemeli")
    for path in a.state.iterdir():
        check(not path.is_file() or second.encode() not in path.read_bytes(), f"addaki anahtar uygulamanın dosyalarına yazılmamalı: {path.name}")
    a.rewrite(U3, title="Temiz ad")
    check(a.sync()["secrets"] == [], "ad değişince oturum gitmeli")
    b.sync()
    quiet(a, b)
    print("E59 içinde erişim anahtarı olan oturum sorulmadan gönderilmez, izin verilince gider: tamam")


def kept_here(base):
    a, b = fresh(base, "MacA", "MacB")
    family(a)
    a.sync()
    b.sync()
    a.cli("keep", S3, "on")
    rows = a.rows()
    check(rows[S3]["keptHere"] and rows[S2]["keptHere"] and not rows[S1]["keptHere"], f"tutulan oturumun alt oturumu da tutulmalı: {rows}")
    before = tree(base)
    a.append(a.transcript(demo(a), S2), lines("a-gizli", 2, day=2))
    a.rewrite(U3, title="Gizli ad", lastActivityAt=900)
    start(a, S1, U1, title="Başka yeni", lastActivityAt=900)
    b.append(b.transcript(demo(b), S3), lines("b-yeni", 2, day=2))
    b.sync()
    here = a.transcript(demo(a), S3).read_bytes()
    a.sync()
    names = tree(base)
    kept = lambda listing: sorted(n for n in listing if any(x in n for x in (S2, U2, U3)))
    check(kept(names) == kept(before), f"tutulan oturumdan hiçbir şey gitmemeli, repodaki de silinmemeli: {set(kept(names)) ^ set(kept(before))}")
    check(a.transcript(demo(a), S3).read_bytes() == here, "tutulan oturuma öteki Mac'ten bir şey inmemeli")
    b.sync()
    check(b.read_record(U1)["title"] == "Başka yeni" and b.read_record(U3)["title"] == "Üst", "öteki oturumlar eşitlenmeye devam etmeli")

    folder = a.home + "/Projects/gizli"
    a.cli("keep", folder, "on")
    a.write(a.transcript(demo(a).replace("demo", "gizli"), S4), lines("k", 3))
    a.record(U4, cliSessionId=S4, cwd=folder, title="Klasörde", titleSource="auto", lastActivityAt=100, completedTurns=1)
    talk = lambda cwd: lines("t", 3).replace(b'"cwd":"/w"', f'"cwd":"{cwd}"'.encode())
    a.write(a.transcript(demo(a).replace("demo", "gizli"), S5), talk(folder))
    a.write(a.transcript(demo(a).replace("demo", "gizli-alt"), S6), talk(folder + "/alt"))
    other = S6[:-1] + "7"
    a.write(a.transcript(demo(a).replace("demo", "gizli-komsu"), other), talk(folder + "-komsu"))
    report = a.sync()
    names = tree(base)
    check(not [n for n in names if any(x in n for x in (S4, S5, S6, U4))], "tutulan klasördeki yeni oturumlar, terminaldekiler ve alt klasördekiler de gitmemeli")
    check(any(other in n for n in names), "adı benzeyen komşu klasör eşitlenmeli")
    check(report["uploadedFiles"] == 1, f"yalnız komşu klasörün dökümü gitmeli: {report['uploadedFiles']}")

    marks = a.state / "kept-here.json"
    saved = marks.read_bytes()
    marks.write_bytes(b"{bozuk")
    done = run(a, "sync", "--json")
    check(done.returncode != 0 and "okunamadı" in done.stderr, f"liste okunamıyorsa eşitleme durmalı: {done.returncode} {done.stdout[-300:]}{done.stderr[-300:]}")
    check(tree(base) == names, "liste okunamıyorken hiçbir şey gitmemeli")
    marks.write_bytes(saved)

    with open(a.state / "lock", "a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        a.cli("keep", S1, "on", expect=1)
    check(marks.read_bytes() == saved, "eşitleme sürerken liste değişmemeli")

    session, uuid = lambda n: S6[:-2] + f"9{n}", lambda n: U6[:-2] + f"9{n}"
    remote_key = lambda name: demo(b).replace("demo", name)
    parent = {"sessionId": f"local_{U3}", "sideSession": True}
    b.write(b.transcript(remote_key("gizli-alt"), session(1)), talk(b.home + "/Projects/gizli/alt"))
    b.write(b.transcript(remote_key("gizli-alt"), session(2)), talk(b.home + "/Projects/gizli/alt"))
    b.record(uuid(2), cliSessionId=session(2), cwd=b.home + "/Projects/gizli/alt", title="Alt klasörde", titleSource="auto", lastActivityAt=100, completedTurns=1)
    start(b, session(3), uuid(3), title="Yeni alt", spawnedFrom=parent, displayParentSessionId=f"local_{U3}")
    start(b, session(4), uuid(4), title="Yalnız repoda")
    a.cli("keep", a.home + "/Projects/iki-ad", "on")
    a.write(a.transcript(demo(a).replace("demo", "iki-ad"), session(5)), talk(a.home + "/Projects/iki/ad"))
    b.sync()
    a.cli("keep", session(4), "on")
    mine = lambda n: list(a.projects.rglob(f"*{session(n)}*")) + list(a.records.rglob(f"*{uuid(n)}*"))
    for _ in range(2):
        a.sync()
        check(not any(mine(n) for n in (1, 2, 3, 4)), f"tutulan klasörün altındakiler, sonradan açılan alt oturum ve yalnız repoda olan inmemeli: {[mine(n) for n in (1, 2, 3, 4)]}")
    check(not any(uuid(n) in (a.state / "origins.json").read_text() for n in (2, 3, 4)), "tutulan oturumların ilk yeri de alınmamalı")
    check(any(session(5) in n for n in tree(base)), "adı aynı biçimde kodlanan başka klasör eşitlenmeli")
    a.cli("keep", session(4), "off")
    a.sync()
    check(mine(4) and not mine(3), "yalnız repoda olan oturumun işareti kaldırılabilmeli")

    a.cli("keep", S3, "off")
    a.cli("keep", folder, "off")
    a.sync()
    b.sync()
    names = tree(base)
    check(all(any(x in n for n in names) for x in (S4, S5, S6, U4)), "geri alınınca klasördekiler gitmeli")
    check(a.transcript(demo(a), S3).read_bytes() == b.transcript(demo(b), S3).read_bytes() != here, "geri alınınca öteki Mac'in mesajları inmeli")
    check(a.transcript(demo(a), S2).read_bytes() == b.transcript(demo(b), S2).read_bytes() and b.read_record(U3)["title"] == "Gizli ad", "geri alınınca buradaki yenilikler gitmeli")
    check(all(mine(n) for n in (1, 2, 3)), "geri alınınca öteki Mac'te açılanlar inmeli")
    quiet(a, b)

    both_accounts(a, b)
    a.rewrite(U3, isStarred=True)
    a.sync()
    b.sync()
    check(b.read_record(U3).get("isStarred"), "pin gitmeli")
    a.cli("keep", S3, "on")
    second = a.second() / f"local_{U3}.json"
    put(a, U3, {**json.loads(second.read_text()), "title": "Öteki hesapta", "titleSource": "user", "lastActivityAt": 5000, "isStarred": False})
    a.rewrite(U3, isStarred=False)
    b.rewrite(U1, title="Aradaki", lastActivityAt=6000)
    b.sync()
    a.sync()
    check(a.read_record(U1)["title"] == "Aradaki" and a.read_record(U3)["title"] == "Gizli ad", "tutulan oturumun hesaplardaki kayıtları birbirine uydurulmamalı")
    a.cli("keep", S3, "off")
    a.sync()
    b.sync()
    check(a.read_record(U3)["title"] == b.read_record(U3)["title"] == "Öteki hesapta", "geri alınınca kayıtlar yeniden eşitlenmeli")
    check(not a.read_record(U3).get("isStarred") and not b.read_record(U3).get("isStarred"), "tutulurken kaldırılan pin geri alınınca gitmeli")

    text = lambda *ids: "".join(json.dumps({"type": "user", "uuid": i, "timestamp": f"2026-12-05T10:{n}:00.000Z", "message": {"role": "user", "content": i}, "cwd": "/w"}, separators=(",", ":")) + "\n" for i, n in ids).encode()
    said, undone, again = ("m1", "00"), ("m2", "05"), ("n1", "11")
    talks = lambda mac, n: mac.transcript(demo(mac), session(n)).read_bytes()
    for old, new in ((6, 7), (8, 9)):
        edge = {"id": "g1", "parent": session(old), "child": session(new), "at": 1796464800000 + 600000, "cwd": "/w", "forkPoint": "m1"}
        a.write(a.transcript(demo(a), session(old)), text(said, undone))
        a.write(a.transcript(demo(a), session(new)), text(said, again))
        a.record(uuid(old), cliSessionId=session(new), priorCliSessionIds=[session(old)], cwd=a.home + "/Projects/demo", title="Geri sarılan", titleSource="auto", lastActivityAt=100, completedTurns=1, rewindEdges=[edge])
    a.sync()
    b.sync()
    a.cli("keep", session(7), "on")
    a.cli("keep", session(9), "on")
    b.cli("cut", f"local_{uuid(6)}", "g1")
    a.cli("cut", f"local_{uuid(8)}", "g1")
    b.sync()
    a.sync()
    check(talks(b, 6) == text(said) and talks(a, 6) == text(said, undone), "öteki Mac'teki kesme tutulan oturuma dokunmamalı")
    check(talks(a, 8) == text(said, undone) and not any("/cut/" in n and session(8) in n for n in tree(base)), "tutulan oturumda istenen kesme beklemeli")
    a.cli("keep", session(7), "off")
    a.cli("keep", session(9), "off")
    a.sync()
    b.sync()
    check(all(talks(mac, n) == text(said) for mac in (a, b) for n in (6, 8)), "geri alınınca kesme uygulanmalı")
    quiet(a, b)
    print("E60 bu Mac'te tutulan oturum ve klasör: ne gider ne iner, repodaki kalır, geri alınınca kaldığı yerden sürer: tamam")


SCENARIOS = [recreated, foreign, detached, cleared, deleted_then_added, new_mac, case_variant, addresses,
             recreated_other_first, lost_index, branches, readme_only, rewritten, conversation_accounts,
             held_twice, restored_copy, lost_base, archive_group, two_organizations, later_wins,
             kept_on_cleared, unrelated, fields_with_progress, look, old_report, stopped, flaky_push, aliased, preview, linked, missing_folders, unknown_origin, archive_from_app, purge_disk, purge_all,
             short_side, no_transcript, whole_session, closed_ahead, pinned, quiet_lines, session_marks, live_fork, purge_unseen, pin_order, rewound, versions, family_pin, contained, context_use, archived_section, many_moves, many_purged, hidden_account, fork_parent, updates, english, old_copies, secrets, kept_here]


def main():
    base = Path(sys.argv[1]).resolve()
    if len(sys.argv) > 3 and sys.argv[2] == "--one":
        number = int(sys.argv[3])
        SCENARIOS[number - 1](base / f"e{number}")
        print(f"denetim {t.checks}")
        return
    if base.exists() and any(base.iterdir()):
        raise SystemExit("boş bir klasör verin")
    base.mkdir(parents=True, exist_ok=True)
    jobs = int(os.environ.get("CGS_JOBS") or os.cpu_count() or 4)
    command = lambda number: subprocess.run([sys.executable, "-I", str(Path(__file__).resolve()), str(base), "--one", str(number)],
                                            capture_output=True, text=True)
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        results = list(pool.map(command, range(1, len(SCENARIOS) + 1)))
    total, failed = 0, []
    for number, done in enumerate(results, 1):
        lines = done.stdout.strip().splitlines()
        for line in lines:
            if line.startswith("denetim "):
                total += int(line.split()[1])
            else:
                print(line)
        if done.returncode != 0:
            failed.append(number)
            print(f"E{number} TUTMADI:\n{done.stderr.strip()[-1500:]}")
    if failed:
        raise SystemExit(f"tutmayan senaryolar: {', '.join(f'E{n}' for n in failed)}")
    print(f"hepsi tamam ({total} denetim, {len(SCENARIOS)} senaryo, aynı anda {jobs})")


if __name__ == "__main__":
    main()
