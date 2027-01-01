#!/usr/bin/env python3
"""Compile and exercise startup capture and the real generated replacement script."""
import hashlib, json, os, shlex, shutil, subprocess, tempfile, time, unittest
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
        args=['-GSTheme','Sombre','two words','line\nbreak','trailing\n','back\\slash\\',"a'b",'"quoted"','-leading','','$(touch SHOULD_NOT_EXIST)','λ']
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
            args=['-GSTheme','Sombre','two words','line\nbreak','trailing\n','back\\slash\\',"a'b",'"quoted"','-leading','','$(touch SHOULD_NOT_EXIST)','λ']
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
    def failed_apply(self, d, current_text):
        """The download can't be copied. Returns the script's exit code and final state."""
        d=Path(d); current=d/'installed app'
        if current_text is not None: current.write_text(current_text); current.chmod(0o755)
        self.args=['two words',"a'b",'','λ']
        p=self.probe_run('script',str(d),str(current),str(d/'gone'),*self.args);self.assertEqual(p.returncode,0,p.stderr)
        code=subprocess.run(['sh',str(d/'apply-appimage.sh'),''],timeout=10).returncode
        return code,json.loads((d/'update-state.json').read_text())['status']
    def test_old_version_starts_again_once_after_a_failure(self):
        with tempfile.TemporaryDirectory(prefix='gp-failed-') as d:
            output=Path(d)/'starts'
            app=('#!/usr/bin/python3\nimport json,sys\nstate=json.load(open('+repr(d+'/update-state.json')+'))["status"]\n'
                'open('+repr(str(output))+',"a").write(json.dumps([state,sys.argv[1:]])+"\\n")\n')
            self.assertEqual(self.failed_apply(d,app),(1,'failed'))
            for _ in range(100):
                if output.exists(): break
                time.sleep(.05)
            time.sleep(.5)
            self.assertEqual([json.loads(l) for l in output.read_text().splitlines()],[['failed',self.args]])
    def test_failure_with_no_old_version_starts_nothing(self):
        with tempfile.TemporaryDirectory(prefix='gp-failed-') as d:
            self.assertEqual(self.failed_apply(d,None),(1,'failed'))
            self.assertNotIn('not found',(Path(d)/'apply-appimage.log').read_text())
    # The signed test release in tests/shared/UpdaterHelperRuntime.Tests.ps1.
    PAYLOAD=b'not really an AppImage'
    def make_plan(self, d):
        text=(ROOT/'tests/shared/UpdaterHelperRuntime.Tests.ps1').read_text()
        value=lambda name: text.split('$script:'+name+' = "',1)[1].split('"',1)[0]
        asset=d/'asset'; asset.write_bytes(self.PAYLOAD)
        plan=d/'plan-template.json'
        plan.write_text(json.dumps({'formatVersion':1,
            'package':{'id':'com.example.MyGNUstepApp','backend':'appimage','currentVersion':'1.2.2','channel':'stable','publicEDKey':value('testPublicEDKey')},
            'release':{'version':'1.2.3'},
            'asset':{'backend':'appimage','platform':'linux-x64','kind':'appimage','name':'MyGNUstepApp-1.2.3-x86_64.AppImage','url':asset.as_uri(),
                'sha256':hashlib.sha256(self.PAYLOAD).hexdigest(),'edSignature':value('appImageEdSignature'),'versionSignature':value('appImageVersionSignature')}}))
        work=d/'work'; work.mkdir(); app=d/'app'; app.mkdir(); current=app/'My.AppImage'; current.write_text('old')
        return plan,work,current
    def window(self, plan, work, current, *args):
        p=subprocess.Popen([str(self.probe),'window',str(work),str(current),str(plan),*args],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
        self.addCleanup(lambda: (p.poll() is None and p.kill(), p.wait(), p.stdin.close(), p.stdout.close()))
        self.assertEqual(p.stdout.readline(),'ready\n')
        return p
    def restart(self, p):
        p.stdin.write('\n'); p.stdin.flush()
        answer=p.stdout.readline(); p.wait(timeout=10); return answer
    def wait_for_state(self, work, status):
        for _ in range(200):
            state=json.loads((work/'update-state.json').read_text())
            if state['status']==status: return
            time.sleep(.05)
        self.fail('state is '+state['status'])
    def test_one_window_installs_its_own_update(self):
        with tempfile.TemporaryDirectory(prefix='gp-one-') as d:
            plan,work,current=self.make_plan(Path(d))
            a=self.window(plan,work,current,'of A')
            script,=work.glob('downloads/*/apply-appimage.sh')
            self.assertEqual(script.stat().st_mode & 0o777,0o600)
            self.assertEqual(self.restart(a),'quit\n')
            self.wait_for_state(work,'completed')
            self.assertEqual(current.read_bytes(),self.PAYLOAD)
    def test_a_window_does_not_install_another_ones_update(self):
        for b_running in (True,False):
            with self.subTest(b_running=b_running), tempfile.TemporaryDirectory(prefix='gp-two-') as d:
                plan,work,current=self.make_plan(Path(d))
                a=self.window(plan,work,current,'of A'); b=self.window(plan,work,current,'of B')
                self.assertEqual(len(list(work.glob('downloads/*/apply-appimage.sh'))),2)
                if not b_running: b.kill(); b.wait()
                self.assertIn('refused: Another window',self.restart(a))
                self.assertFalse((work/'apply-request.json').exists())
                self.assertEqual(current.read_text(),'old')
                if b_running:
                    self.assertEqual(self.restart(b),'quit\n'); self.wait_for_state(work,'completed')
                    self.assertEqual(current.read_bytes(),self.PAYLOAD)
    def test_late_state_of_another_window_is_refused(self):
        # B's helper finishes after A has written its plan.
        with tempfile.TemporaryDirectory(prefix='gp-late-') as d:
            plan,work,current=self.make_plan(Path(d))
            b=self.window(plan,work,current,'of B'); late=(work/'update-state.json').read_text()
            a=self.window(plan,work,current,'of A'); (work/'update-state.json').write_text(late)
            self.assertIn('refused: Another window',self.restart(a))
    def test_missing_script_is_refused(self):
        with tempfile.TemporaryDirectory(prefix='gp-gone-') as d:
            plan,work,current=self.make_plan(Path(d))
            a=self.window(plan,work,current,'of A')
            for script in work.glob('downloads/*/apply-appimage.sh'): script.unlink()
            self.assertIn('refused: The prepared update is no longer there',self.restart(a))
    def test_missing_state_is_refused(self):
        with tempfile.TemporaryDirectory(prefix='gp-gone-') as d:
            plan,work,current=self.make_plan(Path(d))
            a=self.window(plan,work,current,'of A'); (work/'update-state.json').unlink()
            self.assertIn('refused: The prepared update is no longer there',self.restart(a))
    def test_another_window_without_a_state_yet_is_refused(self):
        with tempfile.TemporaryDirectory(prefix='gp-early-') as d:
            plan,work,current=self.make_plan(Path(d))
            a=self.window(plan,work,current,'of A'); self.window(plan,work,current,'of B')
            (work/'update-state.json').unlink()
            self.assertIn('refused: Another window',self.restart(a))
    def test_next_launch_clears_the_arguments_whatever_the_status(self):
        for status in ('failed','downloading','preparing','manualActionRequired','readyToApply',None):
            with self.subTest(status=status), tempfile.TemporaryDirectory(prefix='gp-clear-') as d:
                d=Path(d); run=d/'downloads'/'run'; run.mkdir(parents=True)
                holders=[d/'update-plan.json',d/'update-plan.json.Ab12Cd',run/'apply-appimage.sh',run/'apply-appimage.sh.Ab12Cd']
                for f in holders: f.write_text('{}')
                payload=run/'update.AppImage'; payload.write_text('new')
                if status: (d/'update-state.json').write_text(json.dumps({'status':status}))
                owner=subprocess.Popen(['sleep','30'])
                try:
                    holders[0].write_text(json.dumps({'execution':{'owner':{'pid':owner.pid}}}))
                    self.assertEqual(self.probe_run('cleanup',str(d)).returncode,0)
                    self.assertTrue(all(f.exists() for f in holders))
                finally: owner.terminate();owner.wait()
                self.assertEqual(self.probe_run('cleanup',str(d)).returncode,0)
                self.assertEqual([f.name for f in holders if f.exists()],[])
                # A download the user still has to install by hand stays.
                self.assertEqual(payload.exists(),status!='readyToApply')
    def test_abandoned_install_loses_its_arguments(self):
        with tempfile.TemporaryDirectory(prefix='gp-stale-') as d:
            d=Path(d); plan=d/'update-plan.json'; plan.write_text('{}'); request=d/'apply-request.json'; request.write_text('{}')
            (d/'update-state.json').write_text('{"status": "applying"}')
            self.assertEqual(self.probe_run('cleanup',str(d)).returncode,0); self.assertTrue(plan.exists())
            old=time.time()-3600; os.utime(request,(old,old))
            self.assertEqual(self.probe_run('cleanup',str(d)).returncode,0); self.assertFalse(plan.exists())
if __name__=='__main__': unittest.main(verbosity=2)
