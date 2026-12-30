#!/usr/bin/env python3
"""Compile and exercise startup capture and the real generated replacement script."""
import json, os, shlex, shutil, subprocess, tempfile, time, unittest
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
class Relaunch(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix='gp-argv-')
        cls.probe = Path(cls.tmp.name)/'probe'
        cfg = os.environ.get('GNUSTEP_CONFIG', 'gnustep-config')
        flags = shlex.split(subprocess.check_output([cfg, '--objc-flags'], text=True))
        libs = shlex.split(subprocess.check_output([cfg, '--base-libs'], text=True))
        source=Path(cls.tmp.name)/'source'
        shutil.copytree(ROOT/'updater/objc',source/'updater/objc',ignore=shutil.ignore_patterns('*.o','*.a'))
        (source/'tests/fixtures/updater').mkdir(parents=True)
        shutil.copy(ROOT/'tests/fixtures/updater/relaunch-probe.m',source/'tests/fixtures/updater')
        subprocess.run(['make', '-s', '-C', str(source/'updater/objc/GPUpdaterCore')], check=True)
        subprocess.run(['clang', *flags, '-I'+str(source/'updater/objc/GPUpdaterCore/Headers'),
            str(source/'tests/fixtures/updater/relaunch-probe.m'),
            str(source/'updater/objc/GPUpdaterCore/libGPUpdaterCore.a'),
            str(source/'updater/objc/gp-update-helper/Source/monocypher/monocypher.c'),
            str(source/'updater/objc/gp-update-helper/Source/monocypher/monocypher-ed25519.c'),
            *libs, '-o', str(cls.probe)], check=True)
    @classmethod
    def tearDownClass(cls): cls.tmp.cleanup()
    def probe_run(self, *args, packaged=None):
        env={k:v for k,v in os.environ.items() if k!='GP_LAUNCHER_ARGUMENT_COUNT'}
        if packaged is not None: env['GP_LAUNCHER_ARGUMENT_COUNT']=packaged
        return subprocess.run([str(self.probe), *args], capture_output=True, text=True, env=env)
    def test_packaged_arguments_are_left_out(self):
        p=self.probe_run('capture','--packaged','two words','--packaged','user',packaged='2')
        self.assertEqual(p.returncode,0);self.assertEqual(json.loads(p.stdout),['--packaged','user'])
        p=self.probe_run('capture','--packaged',packaged='1')
        self.assertEqual(p.returncode,0);self.assertEqual(json.loads(p.stdout),[])
    def test_bad_packaged_count_is_refused(self):
        for count in ('','-1','2x',' 1','2','99999999999999999999'):
            with self.subTest(count=count):
                p=self.probe_run('capture','user',packaged=count);self.assertEqual(p.returncode,2);self.assertEqual(p.stdout,'')
    def test_packaged_count_is_not_inherited(self):
        self.assertEqual(self.probe_run('environment','user',packaged='0').returncode,0)
    def test_empty_arguments(self):
        p=self.probe_run('capture'); self.assertEqual(p.returncode,0); self.assertEqual(json.loads(p.stdout),[])
    def test_original_vector(self):
        args=['-GSTheme','Sombre','two words',"a'b",'"quoted"','-leading','','$(touch SHOULD_NOT_EXIST)','λ']
        p=self.probe_run('capture',*args);self.assertEqual(p.returncode,0);self.assertEqual(json.loads(p.stdout),args)
    def test_oversized_argument(self):
        p=self.probe_run('capture','x'*32769);self.assertEqual(p.returncode,2);self.assertEqual(p.stdout,'');self.assertNotIn('xxxx',p.stderr)
    def test_capture_failure_continues_with_empty_plan(self):
        p=self.probe_run("fallback", "x"*32769)
        self.assertEqual(p.returncode,0)
        self.assertEqual(json.loads(p.stdout)["execution"]["relaunchArguments"],[])
        self.assertEqual(len(p.stderr.splitlines()),1)
        self.assertNotIn("xxxx",p.stderr)
    def test_private_plan_write(self):
        with tempfile.TemporaryDirectory() as d:
            f=Path(d)/"update-plan.json"
            f.write_text("old"); f.chmod(0o666)
            p=self.probe_run("private",str(f));self.assertEqual(p.returncode,0)
            self.assertEqual(f.stat().st_mode & 0o777,0o600)
            self.assertEqual(f.read_text(),"secret")
    def test_invalid_vectors(self): self.assertEqual(self.probe_run('invalid').returncode,0)
    def test_replacement_and_exact_relaunch(self):
        with tempfile.TemporaryDirectory(prefix='gp-apply-') as d:
            d=Path(d); current=d/'installed app'; downloaded=d/'download'; output=d/'argv.json'
            args=['-GSTheme','Sombre','two words',"a'b",'"quoted"','-leading','','$(touch SHOULD_NOT_EXIST)','λ']
            current.write_text('old'); current.chmod(0o755)
            downloaded.write_text('#!/usr/bin/python3\nimport json,sys\njson.dump(sys.argv[1:],open('+repr(str(output))+',"w"))\n')
            p=self.probe_run('script',str(d),str(current),str(downloaded),*args);self.assertEqual(p.returncode,0,p.stderr)
            self.assertEqual((d/'apply-appimage.sh').stat().st_mode & 0o777,0o600)
            plan=d/'update-plan.json';plan.write_text('private plan')
            sleeper=subprocess.Popen(['sleep','1'])
            try:
                apply=subprocess.Popen(['sh',str(d/'apply-appimage.sh'),str(sleeper.pid)])
                time.sleep(.15);self.assertIsNone(apply.poll());self.assertFalse(output.exists())
                sleeper.wait();self.assertEqual(apply.wait(timeout=10),0)
                for _ in range(100):
                    if output.exists(): break
                    time.sleep(.02)
                self.assertEqual(json.loads(output.read_text()),args)
                self.assertEqual(json.loads((d/'update-state.json').read_text())['status'],'completed')
                self.assertFalse((d/'SHOULD_NOT_EXIST').exists())
                # Another window's plan could be there by now: only a launch clears it, under the lock.
                self.assertEqual(plan.read_text(),'private plan')
                (d/'apply-request.json').write_text('{"version": "2", "backend": "appimage"}')
                owner=subprocess.Popen(['sleep','30'])
                try:
                    plan.write_text(json.dumps({'execution':{'owner':{'pid':owner.pid}}}))
                    self.assertEqual(self.probe_run('cleanup',str(d)).returncode,0)
                    self.assertTrue(plan.exists());self.assertTrue((d/'apply-appimage.sh').exists())
                finally: owner.terminate();owner.wait()
                self.assertEqual(self.probe_run('cleanup',str(d)).returncode,0)
                self.assertFalse((d/'apply-appimage.sh').exists())
                self.assertFalse(plan.exists())
            finally:
                if sleeper.poll() is None: sleeper.terminate();sleeper.wait()
if __name__=='__main__': unittest.main(verbosity=2)
