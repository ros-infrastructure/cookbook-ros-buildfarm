# The plugin manager runs on java, and plugins are installed for (and restart)
# the Jenkins service. Both are already set up when this recipe is included
# from ::jenkins, and then these are no-ops: include_recipe runs a recipe only
# once per converge and a package that is installed is left alone. Including
# them here lets the recipe be converged on its own, as the plugins test suite
# does.
package "openjdk-#{node['jenkins']['master']['jdk_version']}-jdk-headless"
include_recipe 'jenkins::jenkins'
include_recipe 'jenkins::plugin_manager'

template "/var/lib/jenkins/plugins.txt" do
  source "plugins.txt.erb"
  mode "0644"
  owner "jenkins"
  group "jenkins"
  variables(
    plugins: node['ros_buildfarm']['jenkins']['plugins']
  )
end

# Refer to https://github.com/jenkinsci/plugin-installation-manager-tool for
# details about tool usage.
plugin_manager = %w[
  java -jar /usr/local/jenkins/jars/jenkins-plugin-manager.jar
  --plugin-download-directory /var/lib/jenkins/plugins
  --plugin-file /var/lib/jenkins/plugins.txt
  --latest=false
].join(' ')

# Shell that prints the plugin names in one section of the plugin manager's
# --list output, which it writes to stderr. An empty section reads "-none-",
# which is not printed. Fails if the plugin manager does.
list_plugins = lambda do |section|
  <<~SH.chomp
    out=$(#{plugin_manager} --list --no-download 2>&1 >/dev/null) ||
      { printf '%s\\n' "$out" >&2; exit 1; }
    printf '%s\\n' "$out" |
      awk '/^#{section}:$/{f=1;next} /^$/{f=0} f && $1 != "-none-" {print $1}'
  SH
end

execute 'install-jenkins-plugins' do
  command plugin_manager
  user 'jenkins'
  # Run only when a listed plugin or a dependency is missing or older than the
  # version wanted, so that Jenkins isn't restarted on every converge. The
  # plugin manager never downgrades, so a version older than the installed one
  # doesn't count. If listing fails the install runs anyway, to report it.
  not_if <<~SH
    to_download=$(#{list_plugins.call('Plugins that will be downloaded')}) &&
      test -z "$to_download"
  SH
  notifies :restart, 'service[jenkins]', :delayed
end

# Shell that prints the installed plugins which plugins.txt doesn't resolve to,
# i.e. which are neither listed nor a dependency of a listed plugin. Fails if
# the resolved list is empty (the resolver failed, its output format changed or
# nothing is listed) rather than report every plugin as unlisted.
unlisted_plugins = <<~SH.chomp
  keep=$(#{list_plugins.call('All requested plugins')}) || exit 1
  test -n "$keep" ||
    { echo 'No resolved plugin list, not removing anything' >&2; exit 1; }
  ls /var/lib/jenkins/plugins | sed -n 's/\\.jpi$//p' | grep -vxF "$keep" || true
SH

execute 'remove-unlisted-jenkins-plugins' do
  command <<~SH
    unlisted=$(#{unlisted_plugins}) || exit 1
    for p in $unlisted; do rm -v "/var/lib/jenkins/plugins/$p.jpi"; done
  SH
  user 'jenkins'
  only_if { ::Dir.exist?('/var/lib/jenkins/plugins') }
  # Run only when there is something to remove. If listing fails it runs anyway,
  # to report it.
  only_if <<~SH
    unlisted=$(#{unlisted_plugins}) || exit 0
    test -n "$unlisted"
  SH
  # Jenkins keeps a removed plugin loaded until it restarts.
  notifies :restart, 'service[jenkins]', :delayed
end
