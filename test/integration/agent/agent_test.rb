# InSpec test for recipe ros_buildfarm_deployment::default

# The InSpec reference, with examples and extensive documentation, can be
# found at https://www.inspec.io/docs/reference/resources/

describe port(80), :skip do
  it { should_not be_listening }
end

describe package('docker.io') do
  it { should be_installed }
end

describe package('openjdk-25-jdk-headless') do
  it { should be_installed }
end

describe package('python3-empy') do
  it { should be_installed }
end

# Check the command rather than the package: bzr is a transitional package for
# brz up to 24.04, and from 26.04 only a name that brz provides.
describe command('bzr') do
  it { should exist }
end

describe package('git') do
  it { should be_installed }
end

describe package('mercurial') do
  it { should be_installed }
end

describe package('subversion') do
  it { should be_installed }
end

describe package('qemu-user-static') do
  it { should be_installed }
end
