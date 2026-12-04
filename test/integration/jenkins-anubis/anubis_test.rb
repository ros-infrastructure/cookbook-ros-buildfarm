# Verifies the Anubis nginx configuration rendered by
# templates/nginx/jenkins-webproxy.ssl.conf.erb when node['jenkins']['anubis']
# is enabled. The suite runs with letsencrypt_enabled so that the SSL template
# (the only one carrying the Anubis configuration) is the one installed.
#
# Anubis itself is never installed here, the cookbook does not manage it. The
# recipe's guard against the flag being enabled without a running anubis@jenkins
# unit is skipped in the 'test' chef environment for that reason, so these tests
# cover the rendered configuration rather than a live Anubis instance.

jenkins_site = '/etc/nginx/sites-enabled/jenkins'

# Endpoints which are expected to be challenged by Anubis. The keys are used
# for the test descriptions, the values are the location matchers as rendered
# into the nginx configuration.
anubis_locations = {
  'Anubis static assets' => 'location ^~ /.within.website/',
  'securityRealm' => 'location ~* /securityRealm(/|$)',
  'testReport' => 'location ~* /testReport(/|$)',
  'build console output' => 'location ~* /(console(Full)?|logText/progressive(Text|Html))(/|$)',
}

describe service 'nginx' do
  it { should be_running }
end

describe file jenkins_site do
  it { should exist }

  # The Anubis upstream is served by the anubis@jenkins systemd unit over a
  # unix socket and falls back to Jenkins directly if Anubis is unavailable.
  its('content') { should match(/upstream anubis \{/) }
  its('content') { should match(%r{server unix:/run/anubis/jenkins/instance\.sock fail_timeout=0;}) }

  anubis_locations.each do |name, location|
    it "proxies #{name} to the anubis upstream" do
      block = subject.content[/#{Regexp.escape(location)}.*?\n  \}/m]
      expect(block).not_to be_nil, "no #{location.inspect} block in #{jenkins_site}"
      expect(block).to match(%r{proxy_pass http://anubis;})
      expect(block).to match(/proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;/)
    end
  end

  it 'routes consoleText and testReport/api/json to jenkins with Basic auth and to anubis otherwise' do
    expect(subject.content).to match(
      /map \$http_authorization \$anubis_or_jenkins \{\s*default anubis;\s*"~\*\^Basic " jenkins;\s*\}/m
    )
    basic_auth_location = 'location ~* /(consoleText|testReport/api/json)(/|$)'
    block = subject.content[/#{Regexp.escape(basic_auth_location)}.*?\n  \}/m]
    expect(block).not_to be_nil, "no #{basic_auth_location.inspect} block in #{jenkins_site}"
    expect(block).to match(%r{proxy_pass http://\$anubis_or_jenkins;})
    expect(block).to match(/proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;/)
    test_report_index = subject.content.index(anubis_locations['testReport'])
    expect(test_report_index).not_to be_nil
    expect(subject.content.index(basic_auth_location)).to be < test_report_index
  end

  # Everything which is not explicitly handed to Anubis must still be proxied
  # straight to Jenkins.
  its('content') { should match(%r[location / \{[^}]*proxy_pass http://jenkins;]m) }
end

describe command 'nginx -t' do
  its('exit_status') { should eq 0 }
end
