## Jenkins Server ##


# Normalize attribute hierarchy
# Some attributes were inconsistently nested in the ros_buildfarm cookbook.
# The default and expected attributes have been changed but in order
# to remain compatible with existing configurations a warning is being added
# if the old attributes are set and differ from the new ones.
%w(admin_email server_name).each do |attr|
  if node['ros_buildfarm'][attr] # the old attribute is defined
    if node['ros_buildfarm']['jenkins'][attr].nil?
      Chef::Log.warn(
        "The attribute `node['ros_buildfarm']['#{attr}']` is now `node['ros_buildfarm']['jenkins']['#{attr}']`. " +
        "Support for the previous attribute may be removed in a future release of this cookbook. " +
        "Replacing the `node['ros_buildfarm']['#{attr}']` attribute with `node['ros_buildfarm']['jenkins']['#{attr}']` is recommended."
      )
      node.default['ros_buildfarm']['jenkins'][attr] = node['ros_buildfarm'][attr]
    elsif node['ros_buildfarm']['jenkins'][attr] != node['ros_buildfarm'][attr]
      Chef::Log.warn(
        "The attribute `node['ros_buildfarm']['#{attr}']` is now `node['ros_buildfarm']['jenkins']['#{attr}']`. " +
        "Support for the previous attribute may be removed in a future release of this cookbook. " +
        "Removing the `node['ros_buildfarm']['#{attr}']` attribute is recommended."
      )
      node.default['ros_buildfarm'][attr] = node['ros_buildfarm']['jenkins'][attr]
    end
  end
end

# Run an apt update if one hasn't been run in 24 hours (the default frequency).
# Without this the recipe fails on AWS instances with empty apt caches.
apt_update

# Parametrize java version from attributes
jdk_version = node.default['jenkins']['master']['jdk_version']
package "openjdk-#{jdk_version}-jdk-headless" do
  notifies :restart, 'service[jenkins]', :delayed
end

ruby_block "needrestart-config-jenkins" do
  block do
    file = Chef::Util::FileEdit.new("/etc/needrestart/needrestart.conf")
    file.insert_line_if_no_match(%r[\$nrconf\{override_rc\}\{qr\(\^jenkins\\\.service\$\)\} = 0;], %q[$nrconf{override_rc}{qr(^jenkins\.service$)} = 0;])
    file.write_file
  end
  not_if do
    ::File.exist?('/etc/needrestart/needrestart.conf') &&
      ::File.read('/etc/needrestart/needrestart.conf').include?('$nrconf{override_rc}{qr(^jenkins\.service$)} = 0;')
  end
end

# Jenkins downgrade protection is handled by jenkins::jenkins itself, driven
# by the node['jenkins']['master']['version'] attribute: leave it unset to
# always install the newest package, or pin it to control the installed
# version. See cookbooks/jenkins/recipes/jenkins.rb.
include_recipe 'jenkins::jenkins'

# Increase timeout of jenkins systemd unit
# Timeout extension prevents Jenkins startup failures due to slow init scripts execution
directory '/etc/systemd/system/jenkins.service.d' do
  mode '0755'
  owner 'root'
  group 'root'
end

cookbook_file '/etc/systemd/system/jenkins.service.d/500-timeout.conf' do
  source 'jenkins/service/500-timeout.conf'
  owner 'root'
  group 'root'
  notifies :run, 'execute[systemctl-daemon-reload]', :immediately
end

execute "systemctl-daemon-reload" do
  command "systemctl daemon-reload"
  action :nothing
end

# Set up authentication
chef_user = search('ros_buildfarm_jenkins_users', 'chef_user:true').first
node.run_state[:jenkins_username] = chef_user['username']
node.run_state[:jenkins_password] = chef_user['password']
node.default['jenkins']['executor']['protocol'] = 'http'

# Install plugins required to run ros_buildfarm.
include_recipe '::plugins'

directory '/var/lib/jenkins/init.groovy.d' do
  owner 'jenkins'
  group 'jenkins'
end

# Optionally start Jenkins in quietDown mode after every controller restart.
# Note for Pipeline jobs (workflow-durable-task-step): resuming node() blocks
# stay paused while quietDown is active, and ExecutorStepExecution.AnomalousStatus
# runs 7 minutes after startup and every 5 minutes thereafter, cancelling any
# still-unattached node/sh steps after ~12 minutes. Set
# node['ros_buildfarm']['jenkins']['start_quiet'] = false for unattended
# Pipeline restart recovery, or cancel quietDown within ~12 minutes of startup.
file '/var/lib/jenkins/init.groovy.d/03-start-quiet.groovy' do
  content <<-GROOVY
import jenkins.model.*

Jenkins.get().doQuietDown()
  GROOVY

  mode '0500'
  owner 'jenkins'
  group 'jenkins'
  action node['ros_buildfarm']['jenkins']['start_quiet'] ? :create : :delete
  notifies :restart, 'service[jenkins]', :delayed
end


## Jenkins configuration
# Most of our Jenkins configuration has been consolidated into this one yaml
# file thanks to the Jenkins configuration-as-code plugin which provides a
# stable interface to Jenkins' internal describable and data binding APIs.
# This decreases the configuration file drift based on plugin version artifacts
# and consolidates everything in to the single file.
# The GitHub Pull Request Builder "Shared secret" is only managed for
# environments whose data bag entry defines a `shared_secret` field. The
# server `id` and `credentials_id` must match the live GitHub server entry, so
# they come from the `ghprb_github_auth` environment attributes.
ghprb_credential = {}
if data_bag('ros_buildfarm_secret_text_credentials').include?('github_pull_request_builder')
  ghprb_credential = data_bag_item('ros_buildfarm_secret_text_credentials', 'github_pull_request_builder')[node.chef_environment] || {}
end

template '/var/lib/jenkins/jenkins.yaml' do
  source 'jenkins/jenkins.yaml.erb'
  owner node['jenkins']['master']['user']
  group node['jenkins']['master']['group']
  variables Hash[
    scheme: if node['ros_buildfarm']['letsencrypt_enabled'] then 'https' else 'http' end,
    server_name: node['ros_buildfarm']['jenkins']['server_name'],
    admin_email: node['ros_buildfarm']['jenkins']['admin_email'],
    ghprb_shared_secret: ghprb_credential['shared_secret'],
    ghprb_github_auth: node['ros_buildfarm']['jenkins']['ghprb_github_auth'],
    ghprb_manage_webhooks: node['ros_buildfarm']['jenkins']['ghprb_manage_webhooks'],
    timestamper_all_pipelines: node['ros_buildfarm']['jenkins']['timestamper_all_pipelines'],
    pipeline_durability_hint: node['ros_buildfarm']['jenkins']['pipeline_durability_hint'],
    pipeline_shared_lib_name: node['ros_buildfarm']['jenkins']['pipeline_shared_lib_name'],
    pipeline_shared_lib_remote: node['ros_buildfarm']['jenkins']['pipeline_shared_lib_remote'],
    pipeline_shared_lib_version: node['ros_buildfarm']['jenkins']['pipeline_shared_lib_version'],
    pipeline_shared_lib_path: node['ros_buildfarm']['jenkins']['pipeline_shared_lib_path'],
    pipeline_shared_lib_credentials_id: node['ros_buildfarm']['jenkins']['pipeline_shared_lib_credentials_id'],
  ]
  sensitive true
  notifies :restart, 'service[jenkins]', :delayed
end

## Configuration for the publish-over-ssh plugin.
# TODO: (nuclearsandwich) This is going to require re-organization to suite an all-in-one setup as
# the agent username attribute for the repo host specifically will change.
node.default['ros_buildfarm']['ssh_publisher']['repo_username'] = node['ros_buildfarm']['agent']['agent_username']
# By default we rely expect the repo host to be used for each of the other duties with different remote root directories.
# This bit of Ruby metaprogramming here makes me nervous in a chef recipe.
# I am doing it anyway because I can't bring myself to copy the logic.
# In the long term I expect that this entire configuration may need to be re-thought but for now we're porting it more or less directly from the existing buildfarm_deployment.
%w(hostname username port timeout).each do |attr|
  unless node['ros_buildfarm']['ssh_publisher']["docs_#{attr}"]
    node.default['ros_buildfarm']['ssh_publisher']["docs_#{attr}"] = node['ros_buildfarm']['ssh_publisher']["repo_#{attr}"]
  end
  unless node['ros_buildfarm']['ssh_publisher']["rosdistro_cache_#{attr}"]
    node.default['ros_buildfarm']['ssh_publisher']["rosdistro_cache_#{attr}"] = node['ros_buildfarm']['ssh_publisher']["repo_#{attr}"]
  end
  unless node['ros_buildfarm']['ssh_publisher']["status_page_#{attr}"]
    node.default['ros_buildfarm']['ssh_publisher']["status_page_#{attr}"] = node['ros_buildfarm']['ssh_publisher']["repo_#{attr}"]
  end
end
# Sadly the publish-over-ssh plugin does not completely implement the necessary
# APIs so we have to fall back to the XML configuration file.
template '/var/lib/jenkins/jenkins.plugins.publish_over_ssh.BapSshPublisherPlugin.xml' do
  source 'jenkins/jenkins.plugins.publish_over_ssh.BapSshPublisherPlugin.xml.erb'
  owner node['jenkins']['master']['user']
  group node['jenkins']['master']['group']
  variables Hash[
    plugin_version: node['ros_buildfarm']['jenkins']['plugins']['publish-over-ssh'],
    ssh_key: data_bag_item('ros_buildfarm_publish_over_ssh_key', node.chef_environment)['private_key']
  ]
  notifies :restart, 'service[jenkins]', :delayed
end

# Jenkins authentication.
# This cookbook currently supports two modes of authentication:
# * Jenkins default:
#   This method uses the Jenkins internal user database and manages permissions directly with chef.
# * Groovy scripted:
#   This method can be used to enable more complex authentication / authorization strategies and security realms.

# Create init.groovy.d directory to save important groovy files
directory '/var/lib/jenkins/init.groovy.d' do
  mode '0500'
  owner 'jenkins'
  group 'jenkins'
end

cookbook_file "/var/lib/jenkins/init.groovy.d/10-default-view.groovy" do
  source "jenkins/groovy-scripts/default-view.groovy"
  mode '0500'
  owner 'jenkins'
  group 'jenkins'
  notifies :restart, 'service[jenkins]', :delayed
end

cookbook_file '/var/lib/jenkins/init.groovy.d/20-oh-dear-health.groovy' do
  source 'jenkins/groovy-scripts/oh-dear-health.groovy'
  mode '0500'
  owner 'jenkins'
  group 'jenkins'
  notifies :restart, 'service[jenkins]', :delayed
end

if node['ros_buildfarm']['jenkins']['auth_strategy'] == 'groovy'
  auth_strategy_script = data_bag_item('ros_buildfarm_jenkins_scripts', 'auth_strategy')[node.chef_environment]
  if auth_strategy_script.nil?
    Chef::Log.fatal("No auth strategy script for #{node.chef_environment} in ros_buildfarm_jenkins_scripts but auth_strategy is set to groovy.")
    raise
  end

  file '/var/lib/jenkins/init.groovy.d/01-auth_strategy.groovy' do
    content auth_strategy_script['command']
    mode '0500'
    owner 'jenkins'
    group 'jenkins'
    notifies :restart, 'service[jenkins]', :delayed
  end
elsif node.default['ros_buildfarm']['jenkins']['auth_strategy'] == 'default'
  default_auth_script = <<~GROOVY
    import hudson.model.*
    import jenkins.model.*
    import hudson.security.HudsonPrivateSecurityRealm
    import hudson.security.SecurityRealm

    def jenkins = Jenkins.getInstance()
    // Boolean `!` binds closer than instanceof so parenthesize the instanceof operation
    if (!(jenkins.getSecurityRealm() instanceof HudsonPrivateSecurityRealm)) {
      jenkins.setSecurityRealm(new HudsonPrivateSecurityRealm(false))
      jenkins.save()
    }
  GROOVY

  # Aggregate permissions to assign to each user with a groovy script.
  users_creation_scripts = [
    default_auth_script
  ]

  permissions = []
  data_bag('ros_buildfarm_jenkins_users').sort.each do |id|
    user = data_bag_item('ros_buildfarm_jenkins_users', id)

    if user['permissions']
      user['permissions'].each do |perm|
        permissions << [perm, user['username']]
      end
    end

    # Create users unless the username is anonymous.
    # An anonymous user is used to set permissions for anonymous users but I do
    # not know what would happen if we tried to create a concrete user with the
    # username anonymous so let's just don't.
    next if user['username'] == 'anonymous'

    user_creation_script = <<~GROOVY
      user = hudson.model.User.get("#{user['username']}")
      if (#{!user['email'].nil?}) {
        email = new hudson.tasks.Mailer.UserProperty("#{user['email']}")
        user.addProperty(email)
      }
      password = hudson.security.HudsonPrivateSecurityRealm.Details.fromPlainPassword("#{user['password']}")
      user.addProperty(password)
      keys = new org.jenkinsci.main.modules.cli.auth.ssh.UserPropertyImpl("""#{user['public_keys'].join("\n")}""")
      user.addProperty(keys)
      user.save()
    GROOVY

    users_creation_scripts << user_creation_script
  end

  matrix_auth_permissions_script = <<~GROOVY
      import hudson.security.ProjectMatrixAuthorizationStrategy

      matrix_auth = new ProjectMatrixAuthorizationStrategy()

      #{permissions.map { |p, u| "matrix_auth.add(#{p}, \"#{u}\")" }.join "\n"}

      if (!matrix_auth.equals(jenkins.getAuthorizationStrategy())) {
        jenkins.setAuthorizationStrategy(matrix_auth)
        jenkins.save()
      }
    GROOVY

  users_creation_scripts << matrix_auth_permissions_script

  file '/var/lib/jenkins/init.groovy.d/01-auth_strategy.groovy' do
    content users_creation_scripts.join("\n")
    mode '0500'
    owner 'jenkins'
    group 'jenkins'
    notifies :restart, 'service[jenkins]', :delayed
  end
else
  Chef::Log.warn("Jenkins auth_strategy attribute `#{node['ros_buildfarm']['jenkins']['auth_strategy']}` is unknown. No authentication will be configured.")
end

timezone node['ros_buildfarm']['jenkins']['timezone'] do
  # The JVM reads the time zone at startup.
  notifies :restart, 'service[jenkins]', :delayed
end

## Configure web proxy ##

# Anubis is not installed or managed by this cookbook, it is expected to
# already be running as the anubis@<instance> systemd unit. Refuse to render a
# proxy configuration pointing at a socket nothing is listening on.
#
# This is a ruby_block rather than inline recipe code because chef compiles the
# whole run_list before converging any of it. Inline code runs during the
# compile phase, so a recipe earlier in the run_list which starts Anubis has
# only been compiled by then and has not started anything yet. As a resource
# this runs in converge order, after those recipes have done their work and
# before the nginx configuration below is written.
# Returns the error message when Anubis is not usable, nil when it accepts
# connections. Called from the guard below, so the check runs at converge time
# and the block only runs (and reports a change) when it has to fail the run.
anubis_error = lambda do
  require 'socket'

  anubis_socket = node['anubis']['socket'].to_s
  if anubis_socket.empty?
    next "node['jenkins']['anubis'] is enabled but node['anubis']['socket'] is not set. " \
      "Set it to the listening socket of the Anubis instance in front of Jenkins."
  end

  # Anubis runs as the systemd template unit anubis@<instance>, which keeps
  # its listening socket in /run/anubis/<instance>/instance.sock. This is the
  # path the nginx template proxies to, so the unit name is derived from it
  # rather than spelled out twice.
  anubis_unit = "anubis@#{::File.basename(::File.dirname(anubis_socket))}"

  begin
    ::UNIXSocket.new(anubis_socket).close
    nil
  rescue SystemCallError => e
    "node['jenkins']['anubis'] is enabled but nothing is accepting connections on " \
      "#{anubis_socket} (#{e.class}). Start #{anubis_unit} or set node['jenkins']['anubis'] = false."
  end
end

ruby_block 'verify anubis is accepting connections' do
  block do
    message = anubis_error.call
    raise message if message
  end
  only_if { node['jenkins']['anubis'] && node.chef_environment != 'test' && !anubis_error.call.nil? }
end

package 'nginx'
service 'nginx' do
  action [ :enable, :start]
end
# Disable the default debian server.
file '/etc/nginx/sites-enabled/default' do
  action :delete
  manage_symlink_source false
end

if node['ros_buildfarm']['letsencrypt_enabled']
  server_name = node['ros_buildfarm']['jenkins']['server_name']
  cert_path = "/etc/ssl/certs/#{server_name}/fullchain.pem"
  key_path = "/etc/ssl/private/#{server_name}.key"

  # Bootstrap https with self-signed certificates
  package 'ssl-cert'
  directory "/etc/ssl/certs/#{server_name}"

  execute "cp /etc/ssl/certs/ssl-cert-snakeoil.pem #{cert_path}" do
    not_if "test -r #{cert_path}"
  end
  execute "cp /etc/ssl/private/ssl-cert-snakeoil.key #{key_path}" do
    not_if "test -r #{key_path}"
  end

  # nginx creates only the last component of a proxy_cache_path, and
  # /var/cache/nginx does not exist on Ubuntu.
  directory '/var/cache/nginx/jenkins-static' do
    owner 'www-data'
    group 'www-data'
    recursive true
  end

  template '/etc/nginx/sites-enabled/jenkins' do
    source 'nginx/jenkins-webproxy.ssl.conf.erb'
    variables Hash[
      server_name: node['ros_buildfarm']['jenkins']['server_name'],
      cert_path: cert_path,
      key_path: key_path,
    ]
    notifies :restart, 'service[nginx]', :immediately
  end

  include_recipe "ros_buildfarm::acmesh"

  # Create Let's Encrypt signed cert if it has not already been done.
  execute 'acme-issue-cert' do
    environment 'HOME' => '/root'
    command %W(
      /root/.acme.sh/acme.sh --issue
      --webroot /var/www/html
      --domain #{server_name}
      --fullchain-file #{cert_path}
      --key-file #{key_path}
      --reloadcmd /root/cert-update-hook.sh
      --server letsencrypt
      --force
    )
    not_if {
      # TODO the second guard clause can be removed after >= 0.6.0
      File.directory?("/root/.acme.sh/#{server_name}_ecc") and
      File.read("/root/.acme.sh/#{server_name}_ecc/#{server_name}.conf").match(/Le_ReloadCmd='__ACME_BASE64__START_L3Jvb3QvY2VydC11cGRhdGUtaG9vay5zaA==__ACME_BASE64__END_'/)
    }
    # Test Kitchen instances have no publicly resolvable domain so the ACME
    # challenge can never succeed there. The bootstrap self-signed certificate
    # written above is enough to bring nginx up for the integration tests.
    not_if { node.chef_environment == 'test' }
  end
else
  template '/etc/nginx/sites-enabled/jenkins' do
    source 'nginx/jenkins-webproxy.http.conf.erb'
    variables Hash[
      server_name: node['ros_buildfarm']['jenkins']['server_name']
    ]
    notifies :restart, 'service[nginx]'
  end
end

package 'python3-yaml'

package 'docker.io'

# Setup credentials

credentials_scripts = [
  <<~GROOVY
    import jenkins.model.*
    import com.cloudbees.plugins.credentials.*
    import com.cloudbees.plugins.credentials.impl.*
    import com.cloudbees.plugins.credentials.common.*
    import com.cloudbees.plugins.credentials.domains.*
    import com.cloudbees.jenkins.plugins.sshcredentials.impl.*
    import hudson.util.Secret;
    import org.jenkinsci.plugins.plaincredentials.impl.StringCredentialsImpl;
    import org.jenkinsci.plugins.plaincredentials.StringCredentials;

    global_domain = Domain.global()
    credentials_store = Jenkins.instance.getExtensionList('com.cloudbees.plugins.credentials.SystemCredentialsProvider')[0].getStore()

    available_credentials = CredentialsProvider.lookupCredentials(
      StandardUsernameCredentials.class,
      Jenkins.getInstance(),
      hudson.security.ACL.SYSTEM,
      new SchemeRequirement("ssh")
    )
  GROOVY
]

data_bag('ros_buildfarm_password_credentials').sort.each do |item|
  password_credential = data_bag_item('ros_buildfarm_password_credentials', item)

    credentials_scripts << <<~GROOVY
      credentials = new UsernamePasswordCredentialsImpl(
        CredentialsScope.GLOBAL,
        "#{password_credential['id']}",
        "#{password_credential['description']}",
        "#{password_credential['username'] if password_credential['username']}",
        "#{password_credential['password']}"
      )
      existing_credentials = CredentialsMatchers.firstOrNull(
        available_credentials,
        CredentialsMatchers.withId("#{password_credential['id']}")
      )

      if (existing_credentials != null) {
      credentials_store.updateCredentials(
        global_domain,
        existing_credentials,
        credentials
      )
      } else {
        credentials_store.addCredentials(global_domain, credentials)
      }
    GROOVY
end

data_bag('ros_buildfarm_private_key_credentials').sort.each do |item|
  private_key_credential = data_bag_item('ros_buildfarm_private_key_credentials', item)[node.chef_environment]

    credentials_scripts << <<~GROOVY
      private_key = """#{private_key_credential['private_key']}
      """

      credentials = new BasicSSHUserPrivateKey(
        CredentialsScope.GLOBAL,
        "#{private_key_credential['name']}",
        "#{private_key_credential['username'] if private_key_credential['username']}",
        new BasicSSHUserPrivateKey.DirectEntryPrivateKeySource(private_key),
        "#{private_key_credential['passphrase'] if private_key_credential['passphrase']}",
        "#{private_key_credential['description']}"
      )
      existing_credentials = CredentialsMatchers.firstOrNull(
        available_credentials,
        CredentialsMatchers.withId("#{private_key_credential['id']}")
      )

      if (existing_credentials != null) {
      credentials_store.updateCredentials(
        global_domain,
        existing_credentials,
        credentials
      )
      } else {
        credentials_store.addCredentials(global_domain, credentials)
      }
    GROOVY
end

data_bag('ros_buildfarm_secret_text_credentials').sort.each do |item|
  secret_text_credential = data_bag_item('ros_buildfarm_secret_text_credentials', item)[node.chef_environment]
    credentials_scripts << <<~GROOVY
      secret = new Secret("#{secret_text_credential['secret_text']}")

      credentials = new StringCredentialsImpl(
        CredentialsScope.GLOBAL,
        "#{secret_text_credential['name']}",
        "#{secret_text_credential['description']}",
        secret
      )

      available_secret_text = CredentialsProvider.lookupCredentials(
        StringCredentials.class,
        Jenkins.getInstance(),
        hudson.security.ACL.SYSTEM
      ).findAll({
        it.secret == secret &&
        it.description == "#{secret_text_credential['description']}"
      })

      existing_credentials = available_secret_text.size() > 0 ? available_secret_text[0] : null

      if (existing_credentials != null) {
        credentials_store.updateCredentials(
          global_domain,
          existing_credentials,
          credentials
        )
      } else {
        credentials_store.addCredentials(global_domain, credentials)
      }
    GROOVY
end

file '/var/lib/jenkins/init.groovy.d/02-credentials_config.groovy' do
  content credentials_scripts.join("\n")
  mode '0500'
  owner 'jenkins'
  group 'jenkins'
  notifies :restart, 'service[jenkins]', :delayed
end

cookbook_file "/var/lib/jenkins/init.groovy.d/99-approved_signatures.groovy" do
  source "jenkins/groovy-scripts/approved-signatures.groovy"
  mode '0500'
  owner 'jenkins'
  group 'jenkins'
  notifies :restart, 'service[jenkins]', :delayed
end

service 'jenkins' do
  action :start
end

# Configure agent on jenkins
# TODO: (nuclearsandwich) This is going to require re-organization to suite an all-in-one setup.
node.default['ros_buildfarm']['agent']['nodename'] = 'agent_on_jenkins'
node.default['ros_buildfarm']['agent']['executors'] = 1
node.default['ros_buildfarm']['agent']['labels'] = %w(agent_on_master agent_on_jenkins)
node.default['ros_buildfarm']['jenkins_url'] = 'http://localhost:8080/'

## Postfix and OpenDKIM for SMTP
if node['ros_buildfarm']['smtp']
  include_recipe '::_jenkins_smtp'
end

include_recipe '::agent'

# Groovy system scripts use the master node user, i.e., jenkins (See ros_buildfarm/templates/snippet/builder_system-groovy.xml).
# This is a problem, as the reconfigure jobs need access to views under jenkins-agent user workspace
# Everything under /home/jenkins-agent has 750 permissions, so jenkins user does not have access by default.
# Adding jenkins to the group will give the jenkins admin access to the jenkins agent data.
# Declared after the agent recipe, which creates the jenkins-agent group: :manage does nothing on a missing group.
group 'jenkins-agent' do
  members ['jenkins']
  append true
  action :manage
  notifies :restart, 'service[jenkins]', :delayed
end

group 'docker' do
  members ['jenkins']
  append true
  action :manage
  notifies :restart, 'service[jenkins]', :delayed
end
