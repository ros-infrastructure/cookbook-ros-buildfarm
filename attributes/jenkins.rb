# The system timezone for the Jenkins host.
# Used by Jenkins to determine time in timestamped log files.
default['ros_buildfarm']['jenkins']['timezone'] = 'America/Los_Angeles'

# This cookbook provides two authentication/authorization options.
# The streamlined 'default' option uses Jenkins' own user database and a data bag of Jenkins users
# to configure a basic auth setup.
# If you want your configuration to include any other auth strategies, such as delegation to GitHub or an external auth provider you can set this auth strategy attribute to 'groovy' and add a 'auth_strategy' data bag item to configure authentication via a custom groovy script. The jenkins_users data bag is still used to set a Jenkins user for use by this cookbook and provide credentials for it to use.
default['ros_buildfarm']['jenkins']['auth_strategy'] = 'default'

# The Jenkins server name used by Jenkins internally and as the server name by the nginx reverse proxy. In order to use the Lets Encrypt features this must be a publicly resolvable domain name.
default['ros_buildfarm']['jenkins']['server_name'] = 'ros_buildfarm'

# The email address used by Jenkins as the default from-address for Jenkins emails if SMTP is enabled.
default['ros_buildfarm']['jenkins']['admin_email'] = 'noreply@ros_buildfarm'

# Whether the GitHub Pull Request Builder plugin may create webhooks on the repositories of its jobs.
# When nil the setting is not managed and Jenkins keeps its own value (the plugin default is true).
# Set to false on environments (e.g. staging) that must not register hooks on repositories shared with production.
default['ros_buildfarm']['jenkins']['ghprb_manage_webhooks'] = nil

# When set to true, acme.sh will be installed to provide SSL certificates via LetsEncrypt.org
default['ros_buildfarm']['letsencrypt_enabled'] = false

# When set to true a postfix SMTP server will be configured for use by Jenkins via sendmail.
default['ros_buildfarm']['smtp'] = false

# LTS version of Jenkins to install (https://www.jenkins.io/changelog-stable/)
default['jenkins']['master']['version'] = '2.580.2'

# JDK version to install
default['jenkins']['master']['jdk_version'] = 25

# Flag to enable/disable Anubis
# This only configures nginx assuming Anubis is running as a systemd unit named anubis@jenkins
default['jenkins']['anubis'] = false

# Extra nginx protections for hosts exposed to bot traffic: headless and stale
# browser user agent blocking, an IP blackhole list, rate limiting of Anubis
# challenge submissions, static asset caching and catch-all servers that drop
# requests for unknown hosts. Only takes effect together with `anubis`.
default['jenkins']['bot_hardening'] = false

# Answer 503 for the Jenkins /api/(xml|json|python|schema) endpoints. Disable it
# on hosts whose scripts need to query the API.
default['jenkins']['block_api_endpoints'] = true

# Listening socket of the Anubis instance in front of Jenkins, used by nginx when
# node['jenkins']['anubis'] is enabled. Defaults to the anubis@jenkins systemd unit.
default['anubis']['socket'] = '/run/anubis/jenkins/instance.sock'

# Pipeline execution defaults and opt-in Global Trusted Shared Library settings.
# When pipeline_shared_lib_remote is nil, the JCasC globalLibraries block is omitted
# so environments remain unaffected until they explicitly opt in (e.g. staging).
default['ros_buildfarm']['jenkins']['timestamper_all_pipelines'] = true
default['ros_buildfarm']['jenkins']['pipeline_durability_hint'] = 'SURVIVABLE_NONATOMIC'
default['ros_buildfarm']['jenkins']['pipeline_shared_lib_name'] = 'ros-buildfarm'
default['ros_buildfarm']['jenkins']['pipeline_shared_lib_remote'] = nil
default['ros_buildfarm']['jenkins']['pipeline_shared_lib_version'] = 'master'
default['ros_buildfarm']['jenkins']['pipeline_shared_lib_path'] = 'pipeline-library'
default['ros_buildfarm']['jenkins']['pipeline_shared_lib_credentials_id'] = nil

# Whether Jenkins boots into quietDown mode via init.groovy.d/03-start-quiet.groovy.
# Defaults to true to preserve existing behavior during multi-restart deployments.
# Set to false on hosts running durable Jenkins Pipeline jobs that need unattended
# restart survival: workflow-cps pauses resuming pipelines while quietDown is active,
# and workflow-durable-task-step cancels unattached node/sh blocks after ~12 minutes.
default['ros_buildfarm']['jenkins']['start_quiet'] = true
