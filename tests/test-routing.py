#!/usr/bin/env python3
"""Offline tests only. No VPN, route, DNS or system-proxy changes."""
import json, os, pathlib, subprocess, tempfile, base64, time
ROOT = pathlib.Path(__file__).resolve().parents[1]

def check_dns_startup(core, config, path):
    # Start DNS/outbounds only. No inbounds, listeners, TUN, routes or DNS changes.
    probe = dict(config, inbounds=[], log={'level': 'info'})
    path.write_text(json.dumps(probe))
    with tempfile.TemporaryFile() as output:
        process = subprocess.Popen([str(core), 'run', '-c', str(path)], stdout=output, stderr=output)
        started = False
        try:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                output.seek(0)
                log = output.read().decode(errors='replace')
                if process.poll() is not None:
                    raise AssertionError('DNS initialization failed:\n' + log)
                if 'sing-box started' in log:
                    started = True
                    break
                time.sleep(0.05)
            assert started, 'DNS initialization timed out'
        finally:
            process.terminate()
            try: process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill(); process.wait()

with tempfile.TemporaryDirectory(prefix='ss-ng-tests-') as directory:
    tmp=pathlib.Path(directory)
    for component in ['GCDWebServer','BRLOptionParser']:
        headers=tmp/component;headers.mkdir()
        for path in (ROOT/'Pods'/component).rglob('*.h'):
            (headers/path.name).symlink_to(path)
    for source in ['ShadowsocksX-NG/ProxyConfHelper.m','proxy_conf_helper/main.m']:
        subprocess.run(['clang','-fsyntax-only','-fobjc-arc','-fmodules','-I',str(tmp),str(ROOT/source)],check=True)
    subprocess.run(['swiftc','-frontend','-parse','-swift-version','5',
                    *[str(ROOT/'ShadowsocksX-NG'/name) for name in ['AppDelegate.swift','LaunchAgentUtils.swift','PACUtils.swift','UserRulesController.swift']]],check=True)
    (tmp/'crypto.h').write_text('#import <CommonCrypto/CommonCrypto.h>\n')
    command=['swiftc','-module-cache-path',str(ROOT/'build/routing-swift-cache'),'-import-objc-header',str(tmp/'crypto.h'),
             str(ROOT/'ShadowsocksX-NG/RuleStore.swift'),str(ROOT/'ShadowsocksX-NG/TUNManager.swift'),
             str(ROOT/'tests/RuleTestSupport.swift'),str(ROOT/'tests/RuleDataTests.swift'),'-o',str(tmp/'rules-test')]
    subprocess.run(command,check=True)
    env=dict(os.environ,SS_RULE_TEST_DIR=str(tmp))
    subprocess.run([str(tmp/'rules-test'),str(ROOT/'ShadowsocksX-NG')],check=True,env=env)
    harness=tmp/'tun-config'
    subprocess.run(['clang','-fobjc-arc','-framework','Foundation','-framework','SystemConfiguration',
                    str(ROOT/'tests/TUNConfigHarness.m'),'-o',str(harness)],check=True)
    domains=(ROOT/'ShadowsocksX-NG/rules/mainland-domains.txt').read_text().splitlines()
    cidrs=(ROOT/'ShadowsocksX-NG/rules/mainland-ip.txt').read_text().splitlines()
    request={'mode':'mainland','socksAddress':'127.0.0.1','socksPort':1086,'domains':domains,'cidrs':cidrs,
             'bootstrapDomains':['node.example'],'customRules':[{'domain_suffix':['direct.example'],'outbound':'direct'},
                                                               {'domain_suffix':['proxy.baidu.com'],'outbound':'proxy'}]}
    for mode in ['mainland','global']:
        request['mode']=mode
        path=tmp/'request.json';path.write_text(json.dumps(request))
        generated=subprocess.check_output([str(harness),str(path)])
        config=json.loads(generated)
        assert config['route']['final']=='proxy'
        assert config['inbounds'][0]['dns_mode']=='disabled' # DNS lifecycle is owned by the supervisor.
        assert config['dns']['final']=='dns-proxy'
        assert config['dns']['reverse_mapping'] is True
        assert 'independent_cache' not in config['dns']
        servers = {server['tag']: server for server in config['dns']['servers']}
        assert 'detour' not in servers['dns-direct']
        assert servers['dns-proxy']['detour'] == 'proxy'
        dns=config['dns']['rules']
        for i,rule in enumerate(dns):
            if rule.get('action')=='predefined':
                assert rule['rcode']=='NOERROR' and set(rule['query_type'])=={'AAAA','HTTPS','SVCB'}
            if rule.get('server')=='dns-proxy':
                assert dns[i-1]['action']=='predefined' and dns[i-1]['domain_suffix']==rule['domain_suffix']
        assert dns[0]['domain']==['node.example'] and dns[0]['action']=='predefined'
        assert dns[1]['server']=='dns-direct'
        assert dns[2]['domain_suffix']==['direct.example'] and dns[2]['server']=='dns-direct'
        assert dns[-1]['action']=='predefined' and 'domain_suffix' not in dns[-1]
        rules=config['route']['rules']
        assert rules[-1]=={'ip_version':6,'action':'reject','no_drop':True}
        for i,rule in enumerate(rules):
            if rule.get('outbound')=='proxy':
                expected=dict(rule,ip_version=6,action='reject',no_drop=True)
                del expected['outbound']
                assert rules[i-1]==expected
        assert any(r.get('domain_suffix')==domains for r in config['route']['rules']) == (mode=='mainland')
        assert any(r.get('ip_cidr')==cidrs for r in config['route']['rules']) == (mode=='mainland')
        if mode=='mainland':
            assert dns[-2]['domain_suffix']==domains and dns[-2]['server']=='dns-direct'
            domain_fallback=next(i for i,r in enumerate(rules) if r.get('domain_regex')==['.+'])
            ip_match=next(i for i,r in enumerate(rules) if r.get('ip_cidr')==cidrs)
            assert domain_fallback < ip_match # Unknown domains must keep proxy DNS and proxy routing.
        config_path=tmp/(mode+'.json');config_path.write_bytes(generated)
        core=ROOT/'ShadowsocksX-NG/sing-box'
        if core.exists():
            subprocess.run([str(core),'check','-c',str(config_path)],check=True)
            check_dns_startup(core, config, tmp/(mode+'-dns-startup.json'))
    request['mode']='auto';path.write_text(json.dumps(request))
    assert subprocess.run([str(harness),str(path)],stdout=subprocess.DEVNULL).returncode != 0
    request['mode']='global';request['customRules']=[{'outbound':'proxy','command':['/bin/sh']}];path.write_text(json.dumps(request))
    assert subprocess.run([str(harness),str(path)],stdout=subprocess.DEVNULL).returncode != 0
    print('PASS: restricted root configuration, DNS routing/startup, mainland/global policies, no TUN GFWList')
    template=(ROOT/'ShadowsocksX-NG/abp.js').read_text()
    gfw = [line for line in base64.b64decode((ROOT/'ShadowsocksX-NG/gfwlist.txt').read_bytes()).decode().splitlines() if line and line[0] not in '![' ]
    for mainland in [False,True]:
        proxy='PROXY 127.0.0.1:1087;'
        packed = (tmp/'packed-domains.json').read_text() if mainland else '{"packed":""}'
        js=template.replace('__PROXY__',proxy).replace('__MAINLAND__',json.dumps(mainland))
        js=js.replace('__RULES__',json.dumps([] if mainland else gfw + ['||blocked.example','@@||allowed.example'],indent=2))
        js=js.replace('__USER_RULES__',json.dumps(['||custom.example','@@||direct.example','||localhost']))
        js=js.replace('__DIRECT_DOMAINS__',packed)
        assert len(js.encode()) < 1_048_576, 'PAC exceeds Chromium 1 MB limit'
        print(('Mainland' if mainland else 'GFWList') + ' PAC: ' + str(len(js.encode())) + ' bytes')
        if mainland:
            js+='\nconst expectedDomains = '+json.dumps(domains)+';\nif (Object.keys(mainlandDomains).length !== expectedDomains.length || expectedDomains.some(d => !mainlandDomains[d])) throw Error("Domain packing changed rules");\n'
        js+='''\nconst assert = (host, result) => {const actual = FindProxyForURL('https://' + host + '/', host); if (actual !== result) throw Error(host + ': ' + actual);};\n'''
        expectations={'localhost':'DIRECT;','127.0.0.1':'DIRECT;','::1':'DIRECT;','[::1]':'DIRECT;',
                      'custom.example':proxy,'direct.example':'DIRECT;','www.baidu.com':'DIRECT;',
                      'new-overseas.example':proxy if mainland else 'DIRECT;','blocked.example':proxy,
                      '[2001:4860:4860::8888]':proxy if mainland else 'DIRECT;'}
        for host,result in expectations.items(): js+='assert('+json.dumps(host)+','+json.dumps(result)+');\n'
        (tmp/'pac.js').write_text(js)
        subprocess.run(['node',str(tmp/'pac.js')],check=True)
    print('PASS: PAC policies, exact full-list packing below 1 MB, custom overrides, IPv4/IPv6 loopback')
