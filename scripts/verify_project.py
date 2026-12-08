"""Portable structural checks. This does NOT compile Swift or run an iOS app."""
from pathlib import Path
import json
import plistlib
import re
import struct
import xml.etree.ElementTree as ET
import hashlib

ROOT=Path(__file__).resolve().parents[1]
checks=[]
def require(condition, label):
    if not condition: raise AssertionError(label)
    checks.append(label)

pbx=(ROOT/'Steady.xcodeproj/project.pbxproj').read_text()
definitions=re.findall(r'^([A-F0-9]{24}) = \{',pbx,re.M)
require(len(definitions)==len(set(definitions)), 'Unique Xcode object identifiers')
references=set(re.findall(r'\b[A-F0-9]{24}\b',pbx))
require(references==set(definitions), 'All Xcode object references resolve')
require(pbx.count('productType = "com.apple.product-type.application"')==1 and pbx.count('isa = PBXNativeTarget;')==3, 'One iOS app target, one app-hosted unit test target and one UI test target')
require('XCLocalSwiftPackageReference' in pbx and 'productName = SteadyCore' in pbx, 'Local Swift package linked')
for file in ['SteadyApp.swift','AppStore.swift','ContentView.swift','CloudClient.swift','AccountView.swift','SurvivorProfileView.swift','ActivityLogView.swift']:
    require((ROOT/'Steady'/file).is_file() and f'path = {file};' in pbx, f'Swift source exists and is referenced: {file}')
scheme=ET.parse(ROOT/'Steady.xcodeproj/xcshareddata/xcschemes/Steady.xcscheme')
require(pbx.count('productType = "com.apple.product-type.bundle.ui-testing"')==1 and 'name = SteadyUITests;' in pbx and 'TEST_TARGET_NAME = Steady;' in pbx, 'SteadyUITests UI testing target targets the Steady app')
require('path = SteadyUITests.swift;' in pbx and (ROOT/'SteadyUITests/SteadyUITests.swift').is_file(), 'UI test source exists and is referenced')
require('BlueprintName="SteadyUITests"' in (ROOT/'Steady.xcodeproj/xcshareddata/xcschemes/Steady.xcscheme').read_text(), 'Shared scheme TestAction includes SteadyUITests')
require(scheme.getroot().tag=='Scheme', 'Shared Xcode scheme is well-formed XML')
require('IPHONEOS_DEPLOYMENT_TARGET = 17.0' in pbx, 'iOS deployment target is 17.0')
require(re.search(r'ENABLE_TESTABILITY = YES;[^}]*ONLY_ACTIVE_ARCH = YES;[^}]*\}; name = Debug;',pbx) is not None and 'ONLY_ACTIVE_ARCH = YES' not in ''.join(re.findall(r'buildSettings = \{[^}]*\}; name = Release;',pbx)), 'Project Debug configuration builds only the active arch (matches SteadyCore module arch), Release does not')
entitlements_path=ROOT/'Steady/Steady.entitlements'
require(entitlements_path.is_file(), 'Push entitlements file exists')
entitlements=plistlib.loads(entitlements_path.read_bytes())
require(entitlements.get('aps-environment')=='$(STEADY_APS_ENVIRONMENT)', 'APNs entitlement uses the build environment')
require(pbx.count('CODE_SIGN_ENTITLEMENTS = Steady/Steady.entitlements;')==2, 'Both app configurations include the APNs entitlement')
require('STEADY_APS_ENVIRONMENT = development;' in pbx and 'STEADY_APS_ENVIRONMENT = production;' in pbx and
        '"STEADY_APS_ENVIRONMENT[sdk=iphonesimulator*]" = development;' in pbx and 'STEADY_APNS_PRODUCTION' in pbx,
        'Simulator and Debug registration use sandbox APNs and Release devices use production')
require('INFOPLIST_KEY_UIBackgroundModes = "remote-notification";' in pbx and pbx.count('INFOPLIST_KEY_UIBackgroundModes = "remote-notification";')==2, 'Both app configs declare the remote-notification background mode')
for file in (ROOT/'Steady/Assets.xcassets').rglob('Contents.json'):
    obj=json.loads(file.read_text()); require(obj.get('info',{}).get('version')==1, f'Valid asset manifest: {file.parent.name}')
folder_refs=re.findall(r'lastKnownFileType = folder; path = ([^;]+);',pbx)
require(folder_refs and 'Resources' not in folder_refs, 'No top-level bundle folder reference is named Resources (breaks iOS codesign/install)')
require(not (ROOT/'Steady/Resources').exists(), 'No Steady/Resources directory')
config=plistlib.loads((ROOT/'Steady/SteadyResources/Backend.example.plist').read_bytes())
require(set(config)=={'SUPABASE_URL','SUPABASE_PUBLISHABLE_KEY'}, 'Only public client config keys in template')
require('Steady/SteadyResources/Backend.local.plist' in (ROOT/'.gitignore').read_text().splitlines(), 'Per-machine backend configuration is gitignored')
image=ROOT/'Steady/SteadyResources/Fictional-brain-MRI.png'
raw=image.read_bytes()
require(raw[:8]==b'\x89PNG\r\n\x1a\n' and struct.unpack('>II',raw[16:24])==(1200,1400), 'Fictional MRI PNG has expected format and dimensions')
migration_dir=ROOT/'supabase/migrations'
migrations=sorted(migration_dir.glob('*.sql'))
sql='\n'.join(file.read_text() for file in migrations)
tables=re.findall(r'create table public\.(\w+)',sql)
require(len(tables)==9,'Nine backend tables declared')
for table in tables: require(f'alter table public.{table} enable row level security;' in sql,f'RLS enabled: {table}')
require("with check(private.allowed(circle_id,kind,'edit'))" in sql, 'UPDATE has a WITH CHECK authorization clause')
require('user_metadata' not in sql.replace('-- never user_metadata or a client-selected role.',''), 'No user-editable metadata authorization')
require("false,15728640,array" in sql, 'Private storage bucket has a 15 MB limit')
initial=list(migration_dir.glob('*_steady_initial.sql'))
require(len(initial)==1 and initial[0].read_bytes()==(ROOT/'backend/schema.sql').read_bytes(), 'Initial migration matches the reference schema exactly')
test_count = len(re.findall(r'\bfunc test\w+\s*\(', (ROOT/'Tests/DemoRepositoryTests.swift').read_text()))
require(test_count >= 8, f'{test_count} core Swift tests supplied (not executed here)')
digest=hashlib.sha256(sql.encode()).hexdigest()
result={'status':'PASS','checks':len(checks),'details':checks,'schemaSHA256':digest,'scope':'Structural source/project/asset checks only. Not Swift compilation, XCTest execution, or device validation.'}
(ROOT/'Validation').mkdir(exist_ok=True)
(ROOT/'Validation/source-results.json').write_text(json.dumps(result,indent=2)+'\n')
print(f'PASS: {len(checks)} portable structural checks; no Swift/Xcode compile claimed.')
