#!/usr/bin/env python3
"""Puts the decoder's weights (tiny/naimer.bin) into a Naimer.ipa the public workflow built, on Linux, with nothing
but Python: the weights never leave this PC for GitHub.

    python3 ios/scripts/add_model.py Naimer.ipa tiny/naimer.bin            # writes Naimer-local.ipa
    python3 ios/scripts/add_model.py --check Naimer-local.ipa              # checks an IPA's seals and weights

The file goes into Payload/Naimer.app/PlugIns/NaimerKeys.appex/naimer.bin, where the keyboard looks for it. The IPA's
ad-hoc signatures (the workflow's `codesign -s -` with the entitlements) are sealed again for the new file: the
extension's _CodeSignature/CodeResources gets its hashes, the resource-seal hash in its executable's CodeDirectory
is replaced, and the same is done for the app around it. An ad-hoc CodeDirectory has no certificate over it, so this
is all codesign itself would change; the code pages and the entitlements (the app group SideStore reads) are left
as they are. SideStore then signs the IPA with your Apple Account when it installs it, as for the workflow's IPA.
Before writing anything the script checks the input's seals with the same code, so a layout it does not understand
stops it instead of producing a broken IPA.
"""
import argparse
import hashlib
import plistlib
import posixpath
import struct
import sys
import zipfile

APPEX = 'PlugIns/NaimerKeys.appex'
MODEL = 'naimer.bin'

CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSMAGIC_CODEDIRECTORY = 0xFADE0C02
CSMAGIC_EMBEDDED_ENTITLEMENTS = 0xFADE7171
LC_CODE_SIGNATURE = 0x1D
MH_MAGIC_64 = 0xFEEDFACF
RESOURCE_SLOT = 3  # cdResourceDirSlot: the hash of _CodeSignature/CodeResources
HASHES = {1: hashlib.sha1, 2: hashlib.sha256, 3: hashlib.sha256, 4: hashlib.sha384}


class Bad(Exception):
    pass


class Ipa:
    """The IPA's entries in memory, by name (the zip infos kept for their modes and order)."""

    def __init__(self, path):
        with zipfile.ZipFile(path) as z:
            self.infos = z.infolist()
            self.data = {i.filename: z.read(i) for i in self.infos if not i.is_dir()}
        apps = sorted({n.split('/')[1] for n in self.data if n.startswith('Payload/') and n.count('/') >= 2
                       and n.split('/')[1].endswith('.app')})
        if len(apps) != 1:
            raise Bad(f'expected one Payload/*.app, found {apps}')
        self.app = f'Payload/{apps[0]}/'
        self.appex = self.app + APPEX + '/'
        if self.appex + 'Info.plist' not in self.data:
            raise Bad(f'no {APPEX} in {self.app}')

    def write(self, path, added):
        with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as z:
            for info in self.infos:
                if info.is_dir():
                    z.writestr(info, b'')
                elif info.filename in self.data:
                    out = zipfile.ZipInfo(info.filename, info.date_time)
                    out.external_attr = info.external_attr
                    out.create_system = info.create_system
                    out.compress_type = zipfile.ZIP_DEFLATED
                    z.writestr(out, self.data[info.filename])
            for name in added:
                out = zipfile.ZipInfo(name, self.infos[-1].date_time)
                out.external_attr = (0o100644 << 16)
                out.create_system = 3
                out.compress_type = zipfile.ZIP_DEFLATED
                z.writestr(out, self.data[name])


def executable(ipa, bundle):
    info = plistlib.loads(ipa.data[bundle + 'Info.plist'])
    return bundle + info['CFBundleExecutable']


def signature(binary):
    """(offset of the superblob in the file, its blobs as [(type, offset in superblob, bytes)])"""
    if struct.unpack_from('<I', binary)[0] != MH_MAGIC_64:
        raise Bad('not a thin 64-bit Mach-O (a fat or 32-bit binary is not handled)')
    ncmds = struct.unpack_from('<I', binary, 16)[0]
    at = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from('<II', binary, at)
        if cmd == LC_CODE_SIGNATURE:
            dataoff, datasize = struct.unpack_from('<II', binary, at + 8)
            magic, length, count = struct.unpack_from('>III', binary, dataoff)
            if magic != CSMAGIC_EMBEDDED_SIGNATURE:
                raise Bad('code signature without its superblob')
            blobs = []
            for i in range(count):
                kind, offset = struct.unpack_from('>II', binary, dataoff + 12 + 8 * i)
                _, blen = struct.unpack_from('>II', binary, dataoff + offset)
                blobs.append((kind, offset, binary[dataoff + offset:dataoff + offset + blen]))
            return dataoff, blobs
        at += size
    raise Bad('not signed (no LC_CODE_SIGNATURE): build it with the workflow, which signs it ad hoc')


def directories(binary):
    """[(absolute offset of the CodeDirectory, its bytes)]"""
    dataoff, blobs = signature(binary)
    return [(dataoff + offset, blob) for kind, offset, blob in blobs
            if struct.unpack_from('>I', blob)[0] == CSMAGIC_CODEDIRECTORY]


def resource_slot(directory):
    """(offset of the resource-seal hash in the CodeDirectory, hash size, hash function)"""
    hash_offset, _, special = struct.unpack_from('>III', directory, 16)
    hash_size, hash_type = struct.unpack_from('>BB', directory, 36)
    if special < RESOURCE_SLOT or hash_type not in HASHES:
        raise Bad('CodeDirectory without a resource seal slot')
    return hash_offset - RESOURCE_SLOT * hash_size, hash_size, HASHES[hash_type]


def cdhash(directory):
    _, size, fn = resource_slot(directory)
    return fn(directory).digest()[:20]


def entitlements(binary):
    _, blobs = signature(binary)
    for _, _, blob in blobs:
        if struct.unpack_from('>I', blob)[0] == CSMAGIC_EMBEDDED_ENTITLEMENTS:
            return plistlib.loads(blob[8:])
    return {}


def file_hash(entry, content):
    """What a CodeResources entry should say for `content` (same shape as `entry`)."""
    if isinstance(entry, bytes):
        return hashlib.sha1(content).digest()
    entry = dict(entry)
    if 'hash' in entry:
        entry['hash'] = hashlib.sha1(content).digest()
    if 'hash2' in entry:
        entry['hash2'] = hashlib.sha256(content).digest()
    return entry


def check_bundle(ipa, bundle, problems):
    """Every file the bundle's seal lists has the listed hash, and its executable's slot has the seal's hash."""
    seal_name = bundle + '_CodeSignature/CodeResources'
    if seal_name not in ipa.data:
        problems.append(f'{bundle}: no _CodeSignature/CodeResources')
        return
    seal = plistlib.loads(ipa.data[seal_name])
    for key in ('files', 'files2'):
        for name, entry in seal.get(key, {}).items():
            if isinstance(entry, dict) and 'cdhash' in entry:
                nested = bundle + name + '/'
                got = [cdhash(d) for _, d in directories(ipa.data[executable(ipa, nested)])]
                if entry['cdhash'] not in got:
                    problems.append(f'{bundle}{name}: nested cdhash differs')
                continue
            if isinstance(entry, dict) and entry.get('optional') and bundle + name not in ipa.data:
                continue
            content = ipa.data.get(bundle + name)
            if content is None:
                problems.append(f'{bundle}{name}: sealed but missing')
            elif file_hash(entry, content) != entry:
                problems.append(f'{bundle}{name}: hash differs from the seal ({key})')
    for _, directory in directories(ipa.data[executable(ipa, bundle)]):
        at, size, fn = resource_slot(directory)
        if directory[at:at + size] != fn(ipa.data[seal_name]).digest()[:size]:
            problems.append(f'{bundle}: the executable does not seal this CodeResources')


def check(ipa, model=None):
    problems = []
    for bundle in (ipa.appex, ipa.app):
        check_bundle(ipa, bundle, problems)
    groups = entitlements(ipa.data[executable(ipa, ipa.appex)]).get('com.apple.security.application-groups')
    if not groups:
        problems.append('the extension lost its app group entitlement')
    if model is not None:
        got = ipa.data.get(ipa.appex + MODEL)
        if got is None:
            problems.append(f'no {MODEL} in the extension')
        elif hashlib.sha256(got).digest() != hashlib.sha256(model).digest():
            problems.append(f'{MODEL} differs from the weights given')
        appex_seal = plistlib.loads(ipa.data[ipa.appex + '_CodeSignature/CodeResources'])
        if MODEL not in appex_seal.get('files2', {}):
            problems.append(f'{MODEL} is not sealed in the extension')
    return problems


def reseal(ipa, bundle):
    """Writes the bundle's executable's resource slot(s) for its current CodeResources."""
    seal = ipa.data[bundle + '_CodeSignature/CodeResources']
    name = executable(ipa, bundle)
    binary = bytearray(ipa.data[name])
    for start, directory in directories(bytes(binary)):
        at, size, fn = resource_slot(directory)
        binary[start + at:start + at + size] = fn(seal).digest()[:size]
    ipa.data[name] = bytes(binary)


def add_model(ipa, model):
    added = []
    if ipa.appex + MODEL not in ipa.data:
        added.append(ipa.appex + MODEL)
    ipa.data[ipa.appex + MODEL] = model

    # the extension's seal: the weights as one more resource
    seal_name = ipa.appex + '_CodeSignature/CodeResources'
    seal = plistlib.loads(ipa.data[seal_name])
    files2 = seal.setdefault('files2', {})
    shape = next((e for e in files2.values() if isinstance(e, dict) and 'cdhash' not in e), {'hash2': b''})
    seal.setdefault('files', {})[MODEL] = hashlib.sha1(model).digest()
    files2[MODEL] = file_hash(shape, model)
    ipa.data[seal_name] = plistlib.dumps(seal, fmt=plistlib.FMT_XML)
    reseal(ipa, ipa.appex)

    # the app's seal: the extension as nested code (its cdhash), or its files one by one, as the workflow's codesign
    # wrote it
    outer_name = ipa.app + '_CodeSignature/CodeResources'
    outer = plistlib.loads(ipa.data[outer_name])
    appex_cdhashes = [cdhash(d) for _, d in directories(ipa.data[executable(ipa, ipa.appex)])]
    for key in ('files', 'files2'):
        entries = outer.get(key, {})
        for name, entry in list(entries.items()):
            if isinstance(entry, dict) and 'cdhash' in entry and name == APPEX:
                entry['cdhash'] = appex_cdhashes[0]
            elif name.startswith(APPEX + '/'):
                entries[name] = file_hash(entry, ipa.data[ipa.app + name])
        listed = [entry for name, entry in entries.items() if name.startswith(APPEX + '/')]
        if listed:
            entries[APPEX + '/' + MODEL] = file_hash(listed[0], model)
    ipa.data[outer_name] = plistlib.dumps(outer, fmt=plistlib.FMT_XML)
    reseal(ipa, ipa.app)
    return added


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('ipa')
    parser.add_argument('model', nargs='?', help='the weights (tiny/naimer.bin)')
    parser.add_argument('-o', '--out', help='the IPA to write (default: <ipa>-local.ipa)')
    parser.add_argument('--check', action='store_true', help='only check the IPA (and the weights, if given)')
    args = parser.parse_args()
    try:
        ipa = Ipa(args.ipa)
        model = open(args.model, 'rb').read() if args.model else None
        if args.check:
            problems = check(ipa, model)
            for p in problems:
                print('FAIL', p)
            if problems:
                return 1
            print('OK: seals and entitlements' + (f', {MODEL} as given' if model else ''))
            return 0
        if model is None:
            parser.error('give the weights to add, or --check')
        before = check(ipa)
        if before:
            raise Bad('the input IPA does not check out as the workflow builds it: ' + '; '.join(before))
        added = add_model(ipa, model)
        after = check(ipa, model)
        if after:
            raise Bad('the sealed IPA does not check out: ' + '; '.join(after))
        out = args.out or (args.ipa[:-4] if args.ipa.endswith('.ipa') else args.ipa) + '-local.ipa'
        ipa.write(out, added)
        if check(Ipa(out), model):
            raise Bad(f'{out} does not read back as written')
        print(f'{out}: {posixpath.join(ipa.appex, MODEL)} ({len(model)} bytes, sha256 '
              f'{hashlib.sha256(model).hexdigest()[:16]}…), seals and entitlements checked')
        return 0
    except (Bad, OSError, zipfile.BadZipFile, KeyError, struct.error) as e:
        print(f'error: {e}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
