describe service 'jenkins-agent' do
  it { should be_running }
end

# The jenkins recipe names the agent agent_on_jenkins. Poll for up to 5 minutes:
# the swarm client registers after the delayed Jenkins restart at the end of the
# converge.
describe command(<<~'SH') do
  for i in $(seq 60); do
    out=$(curl -sg -u admin:changeme 'http://localhost:8080/computer/api/json?tree=computer[displayName,offline]')
    echo "$out" | grep -q '"displayName":"agent_on_jenkins[^"]*","offline":false' && break
    sleep 5
  done
  echo "$out"
SH
  its('stdout') { should match(/"displayName":"agent_on_jenkins[^"]*","offline":false/) }
end
