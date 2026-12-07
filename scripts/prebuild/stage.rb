# Prepare a disposable installer and the release it will publish.
require 'fileutils'
require 'json'
require 'yaml'

root, target, destination, cli_image = ARGV
abort 'expected a staging directory, Steam target, tagged destination and CLI image' unless cli_image
scroll_path = File.join(root, 'scroll.yaml')
scroll = YAML.safe_load(File.read(scroll_path))
annotations_path = File.join(root, 'annotations.json')
annotations = JSON.parse(File.read(annotations_path))
sizes = {
  'cs2server' => 95, 'csgoserver' => 45, 'arkserver' => 30,
  'rust-oxide' => 25, 'rust-vanilla' => 25, 'sdtdserver' => 25,
  'gmodserver' => 15, 'pwserver' => 15, 'untserver' => 15, 'pzserver' => 15
}
size = sizes.fetch(target)
raise 'expected a legacy Steam Scroll' if scroll.key?('volumes')
scroll.delete('keepAlivePPM')
chunks = scroll.delete('chunks')
game_chunks = [{'name' => 'server', 'path' => 'data'}]
game_chunks.first['chunks'] = chunks if chunks && !chunks.empty?
workspace_dirs = %w[packet_handler private public].select { |name| File.directory?(File.join(root, name)) }
workspace_dirs.each { |name| game_chunks << {'name' => name.tr('_', '-'), 'path' => name} }
if scroll['ui']
  raise 'expected one legacy dashboard UI declaration' unless scroll['ui'].keys == ['private']
  scroll['ui'] = scroll['ui'].fetch('private').merge('volume' => 'workspace')
end
scroll['volumes'] = {'workspace' => {'size' => "#{size}Gi", 'chunks' => game_chunks}}
scroll.fetch('commands').each_value do |cmd|
  cmd.fetch('procedures').each do |proc|
    Array(proc['mounts']).each do |mount|
      case [mount.fetch('path'), mount['sub_path']]
      when ['/server', nil] then mount['sub_path'] = 'data'
      when ['/runtime', '.'], ['/app/resources/deployment', '.'] then mount.delete('sub_path')
      else raise "Unexpected Steam procedure mount #{mount.inspect}"
      end
      mount['volume'] = 'workspace'
    end
  end
end

# The install and release use the same mounted layout. The publisher has a
# separate volume for metadata, temporary layers, and its short-lived grant.
data = File.join(root, 'data')
workspace = File.join(data, 'workspace')
File.rename(data, File.join(root, 'server-data'))
FileUtils.mkdir_p(workspace)
File.rename(File.join(root, 'server-data'), File.join(workspace, 'data'))
workspace_dirs.each { |name| FileUtils.cp_r(File.join(root, name), workspace) }
release = File.join(data, 'publisher', 'release')
FileUtils.mkdir_p(release)
control = File.join(data, 'publisher', 'control')
FileUtils.mkdir_p(control)
File.chmod(0o777, control) # Only the publisher and its owner-authenticated file service mount it.
%w[.meta private public packet_handler].each do |name|
  source = File.join(root, name)
  FileUtils.cp_r(source, release) if File.exist?(source)
end
image = annotations.fetch('gg.druid.scroll.image')
mount = {'volume' => 'workspace', 'sub_path' => 'data', 'path' => '/server'}
installed = target.start_with?('rust-') ? 'test -s /server/RustDedicated' : 'test -d /server/serverfiles && test -n "$(find /server/serverfiles -type f -size +1024k -print -quit)"'
release_scroll = Marshal.load(Marshal.dump(scroll))
release_size = target == 'cs2server' ? '70Gi' : annotations.fetch('gg.druid.scroll.minDisk', "#{size}Gi")
release_scroll.fetch('volumes').fetch('workspace')['size'] = release_size
release_scroll['commands']['install'] = {'run' => 'once', 'procedures' => [{
  'id' => 'verify', 'image' => image, 'mounts' => [mount], 'command' => ['sh', '-ec', installed]
}]}
File.write(File.join(release, 'scroll.yaml'), YAML.dump(release_scroll))
File.write(File.join(release, 'annotations.json'), JSON.generate(annotations.merge('gg.druid.scroll.minDisk' => release_size)))
FileUtils.mkdir_p(File.join(release, 'data', 'workspace'))
scroll['volumes']['publisher'] = {'size' => "#{size}Gi", 'chunks' => %w[release control].map { |name| {'name' => name, 'path' => name} }}
push = ['druid', 'push', destination, '/publish']
push << '-m' if File.directory?(File.join(release, '.meta'))
scroll['commands']['publish_prebuild'] = {'run' => 'once', 'procedures' => [{
  'id' => 'push', 'image' => cli_image,
  'mounts' => [
    {'volume' => 'publisher', 'path' => '/work'},
    {'volume' => 'publisher', 'sub_path' => 'release', 'path' => '/publish'},
    {'volume' => 'workspace', 'path' => '/publish/data/workspace', 'read_only' => true}
  ],
  'env' => {'DRUID_REGISTRY_TOKEN_FILE' => '/work/control/grant.json', 'TMPDIR' => '/work/control/tmp'},
  'command' => ['sh', '-ec', 'mkdir -p "$TMPDIR"; "$@" > /work/control/result.tmp; mv /work/control/result.tmp /work/control/result', 'push', *push]
}]}
# Steam may install links to host-only paths. Remove them from the disposable
# workspace before archiving. The installed-data check also runs on re-summon.
clean_links = <<~'SH'
  find /server -type l -exec sh -ec '
    for link do
      dest=$(realpath -m -- "$link")
      case "$dest" in /server|/server/*) ;; *) rm -- "$link";; esac
    done
  ' sh {} +
SH
scroll.fetch('commands').fetch('install').fetch('procedures') << {
  'id' => 'verify_installed', 'image' => image, 'mounts' => [mount],
  'command' => ['sh', '-ec', clean_links + installed]
}
File.write(scroll_path, YAML.dump(scroll))
File.write(annotations_path, JSON.generate(annotations.merge('gg.druid.scroll.minDisk' => "#{2 * size}Gi")))
