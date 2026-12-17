#!/usr/bin/env python3
# ctsplan.py MODULE-INFO AOSP GROUPS OUTDIR: the plan of a whole CTS run from the AOSP tree itself.
#   MODULE-INFO  the tree's module-info.json (`m module-info`): every module with its suites and its test configuration
#   AOSP         the tree (the configurations: AndroidTest.xml of each module of the suite "cts")
#   GROUPS       data/cts-groups.txt: which group a module belongs to, and what is outside the product's scope
# It writes into OUTDIR
#   plan.tsv        every test module of the suite: MODULE GROUP KIND STATE HINT PACKAGES WHY CONFIG
#                   KIND   instr (instrumentation in an app: what tests/cts/cts.sh runs), native (a program of the shell),
#                          host (driven from the host through adb), other
#                   STATE  run, or why it is not in a list: scope (GROUPS says so), host, native, root, shell (a setup
#                          command that is no binder command of the shell), storage (files pushed into the shared
#                          storage), tool (a preparer this tool does not do), arch, config (no configuration found)
#                   HINT   the runtime AOSP's configuration expects on a device (s; 0: none given)
#   list-GROUP.txt  the lines for cts.sh (CTSLIST) of the modules with STATE run, one module a line (ctstest.sh: @...)
#   apks-GROUP.txt  the modules to build for it (`m`): the test packages and the helper APKs they install
#   groups.txt      "group GROUP MODULES RUN HINT-SECONDS" in the order of GROUPS, and the counts of each STATE
import json, os, re, sys
import xml.etree.ElementTree as ET

INSTR = {'AndroidJUnitTest', 'InstrumentationTest', 'LibcoreTest'}
NATIVE = {'GTest', 'GoogleBenchmarkTest', 'RustBinaryTest', 'KUnitModuleTest', 'ExecutableTargetTest'}
# preparers that change nothing the tests here need: the device's screen and settings as CTS wants them (the world of
# cts.sh is set up so), the dynamic configuration for host tests, collectors of reports
IGNORED = {'DeviceSetup', 'DynamicConfigPusher', 'ReportLogCollector', 'StayAwakePreparer', 'CrashReporter', 'ApkInstrumentationPreparer',
           'DeviceInteractionHelperInstaller', 'TestSystemAppInstallSetup', 'BusinessLogicPreparer', 'TokenRequirement',
           'PropertyCheck', 'ApkPreconditionCheck', 'PackageInstalledModuleController', 'MediaPreparer', 'DeviceStorageAgeResourcePusher',
           'WindowManagerDeviceSetup', 'ScreenRecordCollector', 'FilesystemLogSaver', 'LocationCheck', 'WifiCheck'}
INSTALLERS = {'SuiteApkInstaller', 'TestAppInstallSetup', 'InstallMultiple', 'CompatibilityTestSuiteApkInstaller'}
ROOT = {'RootTargetPreparer', 'DisableSELinuxTargetPreparer', 'RootPreparer', 'StopServicesSetup', 'RebootTargetPreparer', 'DeviceCleaner',
        'InstallApexModuleTargetPreparer', 'TestAppInstallSetupApex', 'SwitchUserTargetPreparer', 'RunOnSecondaryUserTargetPreparer',
        'CreateUserPreparer', 'RunOnWorkProfileTargetPreparer', 'VisibleBackgroundUserPreparer', 'RunOnSystemUserTargetPreparer'}
# a setup command ctstest.sh (adbsh) runs: the shell's binder commands and AOSP's scripts over cmd; a directory or its removal
# where the pushed files are; a pause; and what has no effect here (a log level; the dialog about an app of a deprecated
# ABI, which no app here is: there are no 32-bit processes; svc: below)
def runs(v):
    w = v.split()
    if not w or re.search(r'[|;&<>$`*]', v): return False
    if w[0] in ('cmd', 'dumpsys', 'settings', 'device_config', 'appops', 'locksettings', 'input', 'pm', 'am', 'wm', 'ime'): return True
    if w[0] in ('mkdir', 'rm'): return all(a.startswith('-') or a.startswith('/data/local/tmp/') for a in w[1:])
    if w[0] == 'sleep': return len(w) == 2
    # the screen that stays on and the networks switched on: the desktop's, as they are (AHL 8.3 §4, §9)
    if w[0] == 'svc': return w[1:] in (['power', 'stayon', 'true'], ['wifi', 'enable'], ['data', 'enable'])
    return w[0] == 'setprop' and len(w) > 1 and (re.match(r'(persist\.)?log\.tag\.', w[1]) or w[1] == 'debug.wm.disable_deprecated_abi_dialog')

def simple(c): return (c or '').rsplit('.', 1)[-1]
def seconds(h):   # runtime-hint: 1h30m, 12m, 45s
    return sum(int(n) * {'h': 3600, 'm': 60, 's': 1}[u] for n, u in re.findall(r'(\d+)\s*([hms])', h or ''))
def options(e):
    o = {}
    for x in e.findall('option'): o.setdefault(x.get('name'), []).append((x.get('key'), x.get('value')))
    return o

def module(name, cfg):
    """-> kind, state, why, hint, lines, apks"""
    try: root = ET.parse(cfg).getroot()
    except (OSError, ET.ParseError) as e: return 'other', 'config', str(e)[:80], 0, [], []
    tests = root.findall('test')
    kinds = {simple(t.get('class')) for t in tests}
    hint = sum(seconds(v) for t in tests for _, v in options(t).get('runtime-hint', []))
    if not tests: return 'other', 'tool', 'no test', hint, [], []
    if kinds & NATIVE: return 'native', 'native', ' '.join(sorted(kinds)), hint, [], []
    if not kinds <= INSTR: return ('host' if any('Host' in k or 'Dalvik' in k or 'Deqp' in k or 'Jar' in k for k in kinds) else 'other'), 'host', ' '.join(sorted(kinds)), hint, [], []
    state, why, pre, setup, teardown, apks = 'run', '', [], [], [], []
    def no(s, w):
        nonlocal state, why
        if state == 'run': state, why = s, w
    for o in root.findall('object'):
        c, opt = simple(o.get('class')), options(o)
        if c == 'DeviceFeatureModuleController':
            pre += ['@feature:' + v for _, v in opt.get('required-feature', [])] + ['@nofeature:' + v for _, v in opt.get('forbidden-feature', [])]
        elif c == 'ArchModuleController' and not any(v in ('x86_64',) for _, v in opt.get('arch', [])): no('arch', ' '.join(v for _, v in opt.get('arch', [])))
    for t in root.findall('target_preparer'):
        c, opt = simple(t.get('class')), options(t)
        if c in INSTALLERS: apks += [v[:-4] for _, v in opt.get('test-file-name', []) if v.endswith('.apk')]
        elif c == 'RunCommandTargetPreparer':
            for k, out in (('run-command', setup), ('teardown-command', teardown)):
                for _, v in opt.get(k, []):
                    v = v.replace('%TEST_USER%', '0')
                    if runs(v): out.append(v)
                    else: no('shell', v[:80])
        elif c in ('PushFilePreparer', 'FilePusher', 'CompatibilityFilePusher'):
            for k, v in opt.get('push', []) + opt.get('push-file', []):
                src, dst = (k, v) if k else (v.split('->', 1) + [''])[:2]
                if dst.startswith('/data/local/tmp/'): pre.append('@push:%s=%s' % (dst, os.path.basename(src)))
                else: no('storage', 'push ' + dst)
        elif c == 'SettingsPreparer':
            ns, key, val = (opt.get(n, [(None, '')])[0][1] for n in ('setting-type', 'device-setting', 'set-value'))
            setup.append('settings put %s %s %s' % (ns, key, val))
        elif c == 'RootTargetPreparer' and opt.get('force-root', [(None, 'true')])[0][1] == 'false': pass   # the tests run without root
        elif c in ROOT: no('root', c)
        elif c not in IGNORED: no('tool', c)
    lines = []
    for t in tests:
        opt = options(t); first = lambda n, d=None: opt.get(n, [(None, d)])[0][1]
        pkg = first('package')
        if not pkg: no('tool', 'no package'); continue
        tok = list(pre)
        own = [a for a in apks if a == name] or apks[:1]   # the test package: the APK of the module's name, else the first
        tok += ['@apk:' + a for a in apks if a not in own]
        for n, f in (('hidden-api-checks', 'no-hidden-api-checks'), ('test-api-access', 'no-test-api-access'), ('isolated-storage', 'no-isolated-storage'),
                     ('window-animation', 'no-window-animation')):
            if first(n) == 'false': tok.append('@' + f)
        args = [(k, v) for k, v in opt.get('instrumentation-arg', [])]
        if simple(t.get('class')) == 'LibcoreTest':   # as tradefed's LibcoreTest: the tests the APK's expectation files name do not run
            args += [('filter', 'com.android.cts.core.runner.ExpectationBasedFilter'), ('core-expectations', ','.join(v for _, v in opt.get('core-expectation', [])))]
        if opt.get('include-annotation'): args.append(('annotation', ','.join(v for _, v in opt['include-annotation'])))
        if opt.get('exclude-annotation'): args.append(('notAnnotation', ','.join(v for _, v in opt['exclude-annotation'])))
        if first('test-timeout'): args.append(('timeout_msec', first('test-timeout')))
        for k, v in args:
            # (AOSP's configurations pass an option of am instrument behind an argument's value: "x --no-window-animation")
            m = re.fullmatch(r'\S+ --([a-z-]+)', v or '')
            if m: tok.append('@' + m[1])
            elif not k or not v or re.search(r'\s', k + v): no('tool', 'argument %s' % k)
            else: tok.append('@e:%s=%s' % (k, v))
        cls = first('class')
        tok.append((cls or '*') + ':21600')
        if not own: no('tool', 'no APK'); continue
        lines.append('%s %s/%s %s' % (own[0], pkg, first('runner', 'androidx.test.runner.AndroidJUnitRunner'), ' '.join(tok)))
    lines = ['setup %s %s' % (lines[0].split()[0], c) for c in setup if lines] + ['teardown %s %s' % (lines[0].split()[0], c) for c in teardown if lines] + lines
    return 'instr', state, why, hint, lines, apks

def main():
    info, aosp, groups, out = sys.argv[1:5]
    rules = []   # REGEX GROUP [SCOPE...]: the first that matches "PATH MODULE"
    for l in open(groups):
        l = l.strip()
        if l and not l.startswith('#'): w = l.split(None, 2); rules.append((re.compile(w[0]), w[1], w[2] if len(w) > 2 else ''))
    mods = {k: v for k, v in json.load(open(info)).items() if 'cts' in v.get('compatibility_suites', []) and (v.get('test_config') or v.get('auto_test_config'))}
    os.makedirs(out, exist_ok=True)
    plan, per = [], {}
    for name in sorted(mods):
        v = mods[name]; path = (v.get('path') or [''])[0]
        group, scope = next(((g, s) for r, g, s in rules if r.search(path + ' ' + name)), ('framework', ''))
        cfgs = [os.path.join(aosp, c) for c in v.get('test_config', [])]
        # a configuration Soong writes at build time: beside the built module, once it is built
        built = os.path.join(os.path.dirname(info), 'testcases', name, name + '.config')
        if (not cfgs or not os.path.exists(cfgs[0])) and os.path.exists(built): cfgs = [built]
        if cfgs: kind, state, why, hint, lines, apks = module(name, cfgs[0])
        else: kind, state, why, hint, lines, apks = ('native' if 'NATIVE_TESTS' in v.get('class', []) else 'other'), 'config', 'generated at build time', 0, [], []
        if kind == 'native' and state == 'config': state = 'native'
        if scope: state, why = 'scope', scope
        g = per.setdefault(group, {'n': 0, 'run': 0, 'hint': 0, 'nohint': 0, 'lines': [], 'apks': set(), 'states': {}})
        g['n'] += 1; g['states'][state] = g['states'].get(state, 0) + 1
        if state == 'run': g['run'] += 1; g['hint'] += hint; g['nohint'] += hint == 0; g['lines'] += lines; g['apks'] |= set(apks) | {name}
        plan.append((name, group, kind, state, str(hint), ','.join(l.split()[1].split('/')[0] for l in lines if not l.startswith(('setup ', 'teardown '))), why, path))
    with open(os.path.join(out, 'plan.tsv'), 'w') as f:
        for p in plan: f.write('\t'.join(p) + '\n')
    order = list(dict.fromkeys(g for _, g, _ in rules)) + ['framework']
    with open(os.path.join(out, 'groups.txt'), 'w') as f:
        for gname in dict.fromkeys(order):
            g = per.get(gname)
            if not g: continue
            if g['lines']:
                open(os.path.join(out, 'list-%s.txt' % gname), 'w').write('\n'.join(g['lines']) + '\n')
                open(os.path.join(out, 'apks-%s.txt' % gname), 'w').write('\n'.join(sorted(g['apks'])) + '\n')
            l = '%s %s %d modules, %d run (hints %d s, %d without), %s' % ('group' if g['lines'] else 'none ', gname, g['n'], g['run'], g['hint'], g['nohint'],
                ' '.join('%s %d' % i for i in sorted(g['states'].items())))
            f.write(l + '\n'); print(l)
    total = {}
    for p in plan: total[p[3]] = total.get(p[3], 0) + 1
    print('cts plan: %d modules: %s' % (len(plan), ' '.join('%s %d' % i for i in sorted(total.items()))))

main()
