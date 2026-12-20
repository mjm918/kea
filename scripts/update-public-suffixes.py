#!/usr/bin/env python3
"""Rebuilds Sources/KeaCore/Safety/PublicSuffixData.swift from the Public Suffix List.

Usage: scripts/update-public-suffixes.py path/to/public_suffix_list.dat
Get the list from https://publicsuffix.org/list/public_suffix_list.dat
"""
import sys

def ascii_form(rule):
    prefix = ''
    if rule.startswith('!') or rule.startswith('*.'):
        prefix, rule = (rule[0], rule[1:]) if rule[0] == '!' else ('*.', rule[2:])
    labels = []
    for label in rule.split('.'):
        try:
            labels.append(label.encode('idna').decode('ascii'))
        except Exception:
            return None
    return prefix + '.'.join(labels)

rules = []
seen = set()
with open(sys.argv[1], encoding='utf-8') as f:
    for line in f:
        line = line.strip()
        if not line or line.startswith('//'):
            continue
        rule = line.split()[0].lower()
        for form in (rule, ascii_form(rule)):
            if form and form not in seen:
                seen.add(form)
                rules.append(form)

out = 'Sources/KeaCore/Safety/PublicSuffixData.swift'
with open(out, 'w', encoding='utf-8') as f:
    f.write('// Made by scripts/update-public-suffixes.py from the Public Suffix List (https://publicsuffix.org),\n')
    f.write('// which is under the Mozilla Public License 2.0. Do not edit by hand.\n\n')
    f.write('enum PublicSuffixData {\n    static let rules = #"""\n')
    f.write('\n'.join(rules))
    f.write('\n"""#\n}\n')
print(f'{len(rules)} rules written to {out}')
