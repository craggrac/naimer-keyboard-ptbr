#!/usr/bin/env python3
"""Checks the project XcodeGen made from ios/project.yml (ios/NaimerPhone.xcodeproj/project.pbxproj): the keyboard
extension and its test bundle compile exactly the decoder module, tiny/*.swift at the top of the repository (not
tiny/tests, tiny/tools or anything else under tiny/), the app compiles none of it, no file of the project is outside
the repository or named by an absolute path, and the weights (naimer.bin) and the counts of someone's own words
(personal.bin) are no file of it (the build copies the weights only when they are there, the counts never).

    python3 ios/scripts/check_project.py [ios/NaimerPhone.xcodeproj]
"""
import os
import re
import sys

TOKEN = re.compile(r'\s+|//[^\n]*|/\*.*?\*/|"((?:[^"\\]|\\.)*)"|([^\s{}()=;,"]+)|([{}()=;,])', re.S)
ESCAPES = {'n': '\n', 't': '\t', '"': '"', '\\': '\\'}


def tokens(text):
    pos = 0
    while pos < len(text):
        match = TOKEN.match(text, pos)
        if not match:
            raise ValueError('project.pbxproj: cannot read at %d: %r' % (pos, text[pos:pos + 40]))
        pos = match.end()
        quoted, bare, punct = match.groups()
        if quoted is not None:
            yield ('s', re.sub(r'\\(.)', lambda m: ESCAPES.get(m.group(1), m.group(1)), quoted))
        elif bare is not None:
            yield ('s', bare)
        elif punct is not None:
            yield ('p', punct)


def parse(text):
    """An old-style (OpenStep) property list: dictionaries, arrays and strings."""
    stream = list(tokens(text))
    pos = 0

    def value():
        nonlocal pos
        kind, tok = stream[pos]
        pos += 1
        if kind == 's':
            return tok
        if tok == '{':
            out = {}
            while stream[pos] != ('p', '}'):
                key = value()
                assert stream[pos] == ('p', '='), 'expected = after %r' % key
                pos += 1
                out[key] = value()
                assert stream[pos] == ('p', ';'), 'expected ; after %r' % key
                pos += 1
            pos += 1
            return out
        if tok == '(':
            out = []
            while stream[pos] != ('p', ')'):
                out.append(value())
                if stream[pos] == ('p', ','):
                    pos += 1
            pos += 1
            return out
        raise ValueError('project.pbxproj: unexpected %r' % tok)

    return value()


def main():
    project = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else
                              os.path.join(os.path.dirname(__file__), '..', 'NaimerPhone.xcodeproj'))
    source_root = os.path.dirname(project)          # ios/, where project.yml is
    repo = os.path.dirname(source_root)
    tiny = os.path.join(repo, 'tiny')
    with open(os.path.join(project, 'project.pbxproj'), encoding='utf-8') as f:
        objects = parse(f.read())['objects']
    errors = []

    # where each file of the project is: groups nest, each path relative to its parent unless rooted elsewhere
    parent = {}
    for oid, obj in objects.items():
        for child in obj.get('children', []):
            parent[child] = oid
    where = {}

    def location(oid):
        if oid in where:
            return where[oid]
        obj = objects[oid]
        tree, path = obj.get('sourceTree', '<group>'), obj.get('path')
        if tree == '<absolute>' or (path or '').startswith('/'):
            errors.append('%s is named by an absolute path (%s)' % (obj.get('name') or path, path))
            out = path or ''
        elif tree == 'SOURCE_ROOT':
            out = os.path.normpath(os.path.join(source_root, path or ''))
        elif tree == '<group>':
            base = location(parent[oid]) if oid in parent else source_root
            out = os.path.normpath(os.path.join(base, path)) if path else base
        else:
            out = None                               # BUILT_PRODUCTS_DIR, SDKROOT, …: not a file of the repository
        where[oid] = out
        return out

    for oid, obj in objects.items():
        if obj.get('isa') not in ('PBXFileReference', 'PBXGroup', 'PBXVariantGroup'):
            continue
        path = location(oid)
        if path is None:
            continue
        if os.path.commonpath([path, repo]) != repo:
            errors.append('%s is outside the repository' % path)
        if os.path.basename(path) == 'naimer.bin':
            errors.append('%s: the weights are no file of the project' % path)
        if path.endswith('personal.bin'):
            errors.append("%s: someone's own words are no file of the project" % path)
        if obj['isa'] == 'PBXFileReference' and os.path.commonpath([path, tiny]) == tiny \
                and os.path.dirname(path) != tiny:
            errors.append('%s: only the top of tiny/ belongs to the keyboard' % os.path.relpath(path, repo))

    wanted = sorted(name for name in os.listdir(tiny) if name.endswith('.swift')) if os.path.isdir(tiny) else []
    if not wanted:
        errors.append('no decoder module at %s/*.swift' % tiny)
    targets = {obj['name']: obj for obj in objects.values() if obj.get('isa') == 'PBXNativeTarget'}
    for name, must in (('NaimerKeys', True), ('NaimerKeysTests', True), ('Naimer', False)):
        target = targets.get(name)
        if target is None:
            errors.append('no target %s' % name)
            continue
        compiled = []
        for phase in target.get('buildPhases', []):
            if objects[phase].get('isa') != 'PBXSourcesBuildPhase':
                continue
            for build_file in objects[phase].get('files', []):
                ref = objects[build_file].get('fileRef')
                path = location(ref) if ref in objects else None
                if path and os.path.commonpath([path, tiny]) == tiny:
                    compiled.append(os.path.relpath(path, tiny))
        compiled.sort()
        if compiled != (wanted if must else []):
            errors.append('%s compiles %s from tiny/, not %s' % (name, compiled, wanted if must else []))
        else:
            print('%s compiles %s' % (name, ', '.join('tiny/' + c for c in compiled) or 'nothing from tiny/'))

    for error in errors:
        print('error: %s' % error, file=sys.stderr)
    sys.exit(1 if errors else 0)


if __name__ == '__main__':
    main()
