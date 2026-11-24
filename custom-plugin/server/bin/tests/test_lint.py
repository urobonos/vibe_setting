"""server_run.lint 단위 대조 — 허용(오탐 0) · 금지(누락 0)."""
import importlib.util
import os
import sys

sys.stdout.reconfigure(encoding="utf-8")
target = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server_run.py")
spec = importlib.util.spec_from_file_location("m", target)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

OK = {
    "awk-gt": "awk '$1 > 5 {print}' /var/log/x",
    "awk-multiline": "awk '\n{ if ($2 > 3) c++ }\nEND { print c > \"/dev/stderr\" }' f",
    "devnull": "grep -c x f 2>/dev/null; ls >/dev/null 2>&1; cmd &>/dev/null; echo x >&2",
    "len": "pw_len=${#PW}; echo $((1<<3)); (( a > b )) && echo y",
    "comment": "# rm -rf / and nginx -T here\necho ok  # mktemp in comment",
    "nginx-v": "nginx -v; /usr/sbin/nginx -v 2>&1",
    "php-ok": "php -d error_log= -d session.auto_start=0 -v",
    "php-ok-quoted": 'php -d "error_log=" -v',
    "php-fpm-name": "ps -ef | grep php-fpm; cat /etc/php-fpm.conf",
    "crontab-l": "crontab -l; crontab -u root -l",
    "rpm-q": "rpm -qa | grep nginx; rpm -q php",
    "git-log": "git --git-dir=/x log -1; git ls-tree HEAD",
    "quoted-gt": 'echo "a > b"; printf "%s\\n" "x>y"',
    "sort-pipe": "sort -u | head",
    "cp-word": 'grep -c cp f; echo "rm"',
    "sha-printf": "printf '%s  %s\\n' abc /etc/nginx/x.conf | sha256sum -c 2>&1",
    "dollar-hash": 'echo "$#" ${#arr[@]}',
}
BAD = {
    "heredoc": "cat <<EOF\nx\nEOF",
    "heredoc-q": "cat <<'EOF'\nx\nEOF",
    "heredoc-dash": "cat <<-EOF\nx\nEOF",
    "herestring": 'grep x <<< "$v"',
    "mktemp": "T=$(mktemp)",
    "redirect": "echo x > /tmp/out",
    "append": "echo x >> out.log",
    "redirect-var": 'echo x > "$f"',
    "nginx-T": "nginx -T",
    "nginx-t": "/usr/sbin/nginx -t",
    "phpfpm-tt": "php-fpm -tt",
    "php-v": "php -v",
    "php74": "/opt/remi/php74/root/usr/bin/php74 -i",
    "rm": "rm -f /tmp/x",
    "sudo-rm": "sudo rm x",
    "xargs-rm": "find . | xargs rm",
    "sed-i": "sed -i s/a/b/ f",
    "systemctl": "systemctl reload nginx",
    "service": "service nginx restart",
    "certbot": "certbot --version",
    "git-status": "git status",
    "tee": "echo x | tee f",
    "crontab-e": "crontab -e",
    "crontab-file": "crontab /tmp/c",
    "httpd-M": "httpd -M",
    "yum": "yum install -y x",
    "kill": "kill -HUP 123",
}
fail = 0
for k, v in OK.items():
    h = m.lint("t.sh", v)
    if h:
        fail += 1
        print("FALSE+", k, h)
for k, v in BAD.items():
    h = m.lint("t.sh", v)
    if not h:
        fail += 1
        print("MISS  ", k)
print(f"lint cases {len(OK) + len(BAD)} fail {fail}")
sys.exit(1 if fail else 0)
