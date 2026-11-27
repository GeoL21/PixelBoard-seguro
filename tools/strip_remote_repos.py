"""Quita de un build.gradle(.kts) los bloques maven { ... } que apuntan a jitpack.io o maven.pkg.github.com.
Uso: python3 -I strip_remote_repos.py archivo [archivo...]"""
import re, sys
for path in sys.argv[1:]:
    s = open(path, encoding='utf-8').read()
    out, i, removed = [], 0, 0
    pat = re.compile(r'maven\s*(\(|\{)')
    while True:
        m = pat.search(s, i)
        if not m:
            out.append(s[i:]); break
        # encontrar el bloque completo balanceando llaves/paréntesis
        j = m.end() - 1; depth = 0; opener = s[j]; closer = ')' if opener == '(' else '}'
        k = j
        while True:
            c = s[k]
            if c in '({': depth += 1
            elif c in ')}': depth -= 1
            k += 1
            if depth == 0: break
        # maven("url") { ... } opcional tras paréntesis
        block = s[m.start():k]
        if re.search(r'jitpack\.io|maven\.pkg\.github\.com', block):
            # quitar la línea completa y comentarios inmediatamente anteriores
            ls = s.rfind('\n', 0, m.start()) + 1
            out.append(s[i:ls]); i = k
            if i < len(s) and s[i] == '\n': i += 1
            removed += 1
        else:
            out.append(s[i:k]); i = k
    res = ''.join(out)
    open(path, 'w', encoding='utf-8').write(res)
    print(f'{path}: {removed} repositorios remotos quitados')
