require 'json'

describe service 'jenkins' do
  it { should be_running }
end

describe service 'nginx' do
  it { should be_running }
end

# Anubis is opt-in via node['jenkins']['anubis'], see the jenkins-anubis suite
# for the enabled case. Match on the directives rather than the word 'anubis'
# because the SSL template carries the Anubis comments unconditionally.
describe file '/etc/nginx/sites-enabled/jenkins' do
  its('content') { should_not match(/upstream anubis \{/) }
  its('content') { should_not match(%r{proxy_pass http://anubis;}) }
end

describe file '/var/lib/jenkins/init.groovy.d/20-oh-dear-health.groovy' do
  it { should exist }
  its('owner') { should eq 'jenkins' }
  its('group') { should eq 'jenkins' }
  its('mode') { should cmp '0500' }
end

describe command("python3 -c \"import urllib.request; r = urllib.request.urlopen('http://127.0.0.1/oh-dear-health'); print(r.status); print(r.headers.get_content_type()); print(r.read().decode())\"") do
  its('exit_status') { should eq 0 }
  it 'returns valid Oh Dear health JSON' do
    status, content_type, body = subject.stdout.split("\n", 3)
    expect(status).to eq('200')
    expect(content_type).to eq('application/json')
    data = JSON.parse(body)
    expect(data['finishedAt']).to be_a(Integer)
    checks = data['checkResults'].each_with_object({}) { |c, h| h[c['name']] = c }
    expect(checks.keys).to include('JenkinsWorkers', 'ShutdownMode')
    expect(checks.values.map { |c| c['status'] }).not_to include('crashed')
    expect([true, false]).to include(checks['JenkinsWorkers']['meta']['built_in_online'])
  end
end
