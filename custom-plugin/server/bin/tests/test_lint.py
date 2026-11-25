"""server_lint 단위 대조 — 허용(오탐 0) · 금지(누락 0)."""
import os
import sys

sys.stdout.reconfigure(encoding="utf-8")
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import server_lint  # noqa: E402

PHP = "php -d error_log= -d session.auto_start=0 -d opcache.enable=0 -d opcache.enable_cli=0"
OK = {
    "awk-gt": "awk '$1 > 5 {print}' /var/log/x",
    "awk-multiline": "awk '\n{ if ($2 > 3) c++ }\nEND { print c > \"/dev/stderr\" }' f",
    "awk-pipe-sort": "awk '{print $1 | \"sort -u\"}' f",
    "awk-getline": "awk 'BEGIN { \"date +%s\" | getline t; print t }'",
    "devnull": "grep -c x f 2>/dev/null; ls >/dev/null 2>&1; cmd &>/dev/null; echo x >&2; echo y 1>&2",
    "len": "pw_len=${#PW}; echo $((1<<3)); (( a > b )) && echo y",
    "comment": "# rm -rf / and nginx -T here\necho ok  # mktemp in comment",
    "hash-in-word": "echo a#b; echo ${x#pre}",
    "nginx-v": "nginx -v; /usr/sbin/nginx -V 2>&1",
    "php-ok": PHP + " -v",
    "php-ok-quoted": PHP.replace("error_log=", '"error_log="') + " -m",
    "php-fpm-v": "php-fpm -d error_log= -d session.auto_start=0 -d opcache.enable=0 -d opcache.enable_cli=0 -v",
    "php-fpm-name": "ps -ef | grep php-fpm; cat /etc/php-fpm.conf",
    "crontab-l": "crontab -l; crontab -u root -l",
    "rpm-q": "rpm -qa | grep nginx; rpm -q php",
    "git-log": "git --git-dir=/x log -1; git ls-tree HEAD",
    "quoted-gt": 'echo "a > b"; printf "%s\\n" "x>y"',
    "sort-pipe": "sort -u | head",
    "cp-word": 'grep -c cp f; echo "rm"',
    "sha-printf": "printf '%s  %s\\n' abc /etc/nginx/x.conf | sha256sum -c 2>&1",
    "dollar-hash": 'echo "$#" ${#arr[@]}',
    "cat-crontab": "cat /etc/crontab",
    "grep-crontab": "grep -c x /etc/crontab",
    "rpm-qi": "rpm -qi php",
    "find-phpfpm-type": "find /etc/php-fpm.d -type f -name '*.conf'",
    "find-exec-ls": "find /var/log/nginx -mtime -1 -exec ls -lt {} +",
    "git-log-checkout": "git --git-dir=/stage.git log -3 -- public/pay/checkout.php",
    "str-compare": '[[ "$a" > "$b" ]] && echo y',
    "quoted-devnull": 'ls > "/dev/null"',
    "kill-0": "kill -0 1234 && echo alive",
    "dq-subst-ok": 'V="$(nginx -v 2>&1)"; echo "$(date +%F)"',
    "if-block": "if [ -f /etc/x ]; then echo y; else echo n; fi",
    "for-loop": "for f in /etc/nginx/*.conf; do wc -l \"$f\"; done",
    "case": 'case "$x" in a) echo a;; *) echo z;; esac',
    "systemctl-status": "systemctl status nginx --no-pager; systemctl is-active php-fpm",
    "service-status": "service nginx status",
    "initd-status": "/etc/init.d/nginx status",
    "curl-stdout": "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/",
    "wget-stdout": "wget -qO- http://127.0.0.1/ | head -1",
    "tar-list": "tar tzf /backup/x.tgz | head",
    "gzip-c": "gzip -dc /var/log/x.gz | tail -1; zcat x.gz | wc -l",
    "sed-n": "sed -n '1,5p' /etc/hosts",
    "sed-warning": "sed -n '/Warning/p; /www/p' f",
    "sed-w-devnull": "sed -n 'w /dev/stdout' f",
    "sort-plain-opts": "sort -u -k2 -t: f",
    "function-ok": "function f { grep -c x f; }; f",
    "arith-only": "(( n = $(grep -c x f) + 1 )); echo $(( n * 2 ))",
    "perl-e": "perl -ne 'print if /x/' f",
    "env-wrap": "LC_ALL=C env TZ=UTC timeout 5 nice -n 19 date",
    "command-v": "command -v rm >/dev/null && echo has",
    "ps-tail": "tail -n 50 /var/log/messages",
    "line-cont": "grep -c \\\n  x f",
    "sudo-ok": "sudo -n -u apache id",
    "git-config-get": "git config --get remote.origin.url",
    "iptables-L": "iptables -L -n",
    "dollar-squote": "echo $'a\\tb'",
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
    "nginx-bare": "nginx",
    "nginx-s-reload": "nginx -s reload",
    "phpfpm-tt": "php-fpm -tt",
    "php-v": "php -v",
    "php74": "/opt/remi/php74/root/usr/bin/php74 -i",
    "rm": "rm -f /tmp/x",
    "sudo-rm": "sudo rm x",
    "xargs-rm": "find . | xargs rm",
    "sed-i": "sed -i s/a/b/ f",
    "sed-ni": "sed -ni s/a/b/p f",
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
    # 명령 치환·묶음 명령 안에 숨은 쓰기
    "dq-mktemp": 'T="$(mktemp)"',
    "dq-php-v": 'V="$(php -v 2>&1 | head -1)"',
    "dq-nginxT": 'C="$(nginx -T 2>&1)"',
    "dq-certbot": 'echo "$(certbot --version)"',
    "dq-redirect": 'echo "$(date > /tmp/x)"',
    "backtick-rm": "echo `rm -f x`",
    "dq-backtick": 'echo "`mktemp`"',
    "proc-subst": "diff <(rm x) /dev/null",
    "bash-c": "bash -c 'echo x > /tmp/leak'",
    "sh-c-rm": "sh -c 'rm -f /tmp/x'",
    "su-c": "su - apache -c 'touch /tmp/x'",
    "eval": "eval 'rm -f x'",
    "trap": "trap 'rm -f x' EXIT",
    "xargs-0-rm": "find /tmp -name x -print0 | xargs -0 rm -f",
    "xargs-r-rm": "ls | xargs -r rm",
    "find-exec-rm": "find /tmp -name x -exec rm -f {} \\;",
    "find-delete": "find /tmp -name x -delete",
    "find-fprint": "find /etc -fprint /tmp/list",
    "if-php": "if php -v >/dev/null 2>&1; then echo y; fi",
    "brace-php": "{ php -v; }",
    "bang-rm": "! rm x",
    "envassign-php": "LC_ALL=C php -v",
    "sudo-u-php": "sudo -u apache php -v",
    "timeout-s-php": "timeout -s KILL 5 php -v",
    "initd-reload": "/etc/init.d/nginx reload",
    "apachectl-restart": "apachectl graceful",
    "perl-i": "perl -pi -e 's/a/b/' /etc/x.conf",
    "curl-o": "curl -s -o /tmp/x http://127.0.0.1/",
    "curl-O": "curl -sO http://127.0.0.1/x",
    "curl-cookiejar": "curl -c /tmp/j http://127.0.0.1/",
    "wget-file": "wget http://127.0.0.1/x",
    "tar-c": "tar czf /tmp/conf.tgz /etc/nginx",
    "tar-x": "tar xzf /backup/x.tgz",
    "gzip": "gzip /var/log/x.log",
    "git-diff": "git --git-dir=/stage/.git --work-tree=/stage diff --stat",
    "git-hash-w": "git hash-object -w /etc/hosts",
    "git-config-set": "git config user.name x",
    "php-errlog-path": "php -d error_log=/tmp/php.log -d session.auto_start=0 -d opcache.enable=0 -d opcache.enable_cli=0 -v",
    "php-no-opcache": "php -d error_log= -v",
    "clobber": "echo x >| /tmp/f",
    "rw-open": "exec 3<>/tmp/f",
    "backslash-rm": "\\rm -f /tmp/x",
    "quoted-rm": "'rm' -f x",
    "abs-rm": "/bin/rm -f x",
    "amp-redirect": "ls &> /tmp/x",
    "fd-redirect": "ls 2> /tmp/err",
    "awk-system": "awk 'BEGIN { system(\"id\") }'",
    "awk-redirect": "awk '{ print > \"/tmp/x\" }' f",
    "awk-pipe-rm": "awk '{ print | \"rm -f x\" }' f",
    "awk-inplace": "gawk -i inplace '{print}' f",
    "mysql": "mysql -e 'select 1'",
    "ssh-hop": "ssh other id",
    "mail": "mail -H",
    "less": "less /var/log/x",
    "tail-f": "tail -f /var/log/x",
    "unclosed-quote": "echo 'abc",
    "hook-url": "curl -s http://127.0.0.1/hook/hook.php",
    "hook-url-enc": "curl -s 'http://127.0.0.1/hook%2Fhook.php'",
    "hook-url-slash": "wget -qO- http://x//hook///hook.php",
    "sort-o": "sort -o /tmp/s f",
    "dd": "dd if=/dev/zero of=/tmp/z count=1",
    "openssl-out": "openssl x509 -in c.pem -out /tmp/c.der",
    "nested-sh-c": "bash -c \"sh -c 'mkdir /tmp/x'\"",
    # 함수 본문·산술 안 명령 치환·묶음 옵션
    "function-oneline": "function f { touch /tmp/x; }; f",
    "function-paren": "function f() { rm /tmp/x; }",
    "arith-subst": "echo $(( $(touch /tmp/x; echo 1) + 1 ))",
    "arith-cmd-subst": "(( $(mkdir /tmp/y; echo 0) ))",
    "arith-backtick": "echo $(( `rm /tmp/z; echo 2` ))",
    "sort-uo": "sort -uo /tmp/s f",
    "sort-no-attached": "sort -no/tmp/s f",
    "sed-w-cmd": "sed -n 'w /tmp/out' f",
    "sed-w-addr": "sed -n '/x/w /tmp/out' f",
    "sed-s-w-flag": "sed 's/a/b/w /tmp/out' f",
    "sed-e-w": "sed -e 's/a/b/gw /tmp/out' f",
    "hook-url-dot": "curl -s http://x/hook/./hook.php",
}

fail = 0
for k, v in OK.items():
    h = server_lint.lint_text(v, "t.sh")
    if h:
        fail += 1
        print("FALSE+", k, h)
for k, v in BAD.items():
    h = server_lint.lint_text(v, "t.sh")
    if not h:
        fail += 1
        print("MISS  ", k)

# 여러 파일 이어 붙임 — 따옴표가 파일 경계를 넘으면 원격과 같게 본다
h = server_lint.lint_files([("a.sh", "echo '"), ("b.sh", "'; rm -rf /tmp/x; echo '")])
if not h:
    fail += 1
    print("MISS   concat-quote")
# 줄 번호가 파일별로 맞는지
h = server_lint.lint_files([("a.sh", "echo 1\necho 2"), ("b.sh", "echo 3\nrm x")])
if h != ["b.sh:2 파일 쓰기 명령(rm)"]:
    fail += 1
    print("LINE   map", h)

n = len(OK) + len(BAD) + 2
print(f"lint cases {n} fail {fail}")
sys.exit(1 if fail else 0)
