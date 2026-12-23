#!/usr/bin/env ruby
# Validate rendered, credential-free GitOps sources without a live cluster.
require 'open3'
require 'pathname'
require 'yaml'

root = Pathname.new(ARGV.fetch(0, File.expand_path('../..', __dir__)))
registry = root.join('gitops/platform/ingress/hosts.env')
owners = {}
registry.each_line do |line|
  line = line.strip
  next if line.empty? || line.start_with?('#')
  hostname, owner = line.split('=', 2)
  abort "Invalid hostname ownership entry: #{hostname}" unless hostname.match?(/\A[a-z0-9-]+(?:\.[a-z0-9-]+)+\z/) && owner&.match?(/\A[a-z0-9-]+\/[a-z0-9-]+\z/)
  abort "Duplicate hostname assignment: #{hostname}" if owners.key?(hostname)
  owners[hostname] = owner
end

def manifests(path)
  output, error, status = Open3.capture3('kubectl', 'kustomize', path.to_s)
  abort "Unable to render #{path}: #{error}" unless status.success?
  output.split(/^---\s*$/).map do |document|
    YAML.safe_load(document, aliases: false)
  end.compact
end

def validate_containers(pod, app_name, owner, disabled)
  (pod.fetch('containers') + pod.fetch('initContainers', [])).each do |container|
    image = container.fetch('image')
    abort "Image must use a reviewed private registry digest for #{owner}" unless image.match?(%r{\Aregistry\.invalid/#{Regexp.escape(app_name)}/[a-z0-9._-]+@sha256:[0-9a-f]{64}\z}) && (disabled || !image.end_with?('0' * 64))
    resources = container.fetch('resources', {})
    abort "Missing bounded resources for #{owner}" unless %w[requests limits].all? { |key| %w[cpu memory ephemeral-storage].all? { |name| resources.fetch(key, {}).key?(name) } }
  end
end

seen = {}
platform = root.join('gitops/platform')
paths = [platform] + root.join('gitops/apps').children.select { |path| path.join('kustomization.yaml').file? }
paths.each do |path|
  is_app = path != platform
  rendered = manifests(path)
  if is_app && path.basename.to_s == "uchiva"
    deployments = rendered.select { |resource| resource["kind"] == "Deployment" }
    abort "Uchiva requires the runtime and push proxy deployments" unless deployments.map { |d| d.dig("metadata", "name") }.sort == %w[push-proxy uchiva]
    releases = deployments.map do |d|
      spec = d.fetch("spec")
      abort "Uchiva requires at most one replica and Recreate" unless [0, 1].include?(spec["replicas"]) && spec.dig("strategy", "type") == "Recreate"
      [spec["replicas"], spec.dig("template", "metadata", "annotations", "platform.vhonta.dev/source-revision"), spec.dig("template", "spec", "containers", 0, "image")]
    end
    abort "Uchiva runtime and proxy must share one reviewed release" unless releases.uniq.size == 1
    cronjobs = rendered.select { |resource| resource["kind"] == "CronJob" }
    abort "Uchiva requires the uchiva-housekeeping CronJob" unless cronjobs.map { |c| c.dig("metadata", "name") } == %w[uchiva-housekeeping]
    deployment_release = releases.first[1, 2]
    cronjobs.each do |c|
      template = c.dig("spec", "jobTemplate", "spec", "template")
      cron_release = [template&.dig("metadata", "annotations", "platform.vhonta.dev/source-revision"), template&.dig("spec", "containers", 0, "image")]
      abort "Uchiva CronJob must share one reviewed release with deployments" unless cron_release == deployment_release
    end
  end
  rendered.each do |manifest|
    kind = manifest.fetch('kind')
    metadata = manifest.fetch('metadata')
    owner = "#{metadata['namespace']}/#{metadata['name']}"
    if is_app
      abort "Forbidden namespace or resource in #{path.basename}: #{owner} #{kind}" unless metadata['namespace'] == path.basename.to_s && %w[Deployment CronJob Service ConfigMap Ingress].include?(kind)
    end
    if is_app && kind == 'Service'
      spec = manifest.fetch('spec')
      abort "Public or external service forbidden for #{owner}" unless spec.fetch('type', 'ClusterIP') == 'ClusterIP' && spec.fetch('externalIPs', []).empty?
    end
    if kind == 'Ingress'
      spec = manifest.fetch('spec')
      rules = spec.fetch('rules', [])
      abort "Ingress #{owner} requires approved explicit TLS routes" if spec['ingressClassName'] != 'traefik' || spec['defaultBackend'] || rules.empty?
      annotations = metadata.fetch('annotations', {})
      expected_middleware = "#{metadata['namespace']}-#{metadata['name']}-limits@kubernetescrd"
      abort "Ingress #{owner} lacks its approved HTTPS settings" unless annotations['traefik.ingress.kubernetes.io/router.entrypoints'] == 'websecure' && %w[staging letsencrypt].include?(annotations['traefik.ingress.kubernetes.io/router.tls.certresolver']) && annotations['traefik.ingress.kubernetes.io/router.middlewares'] == expected_middleware
      abort "Uchiva requires the production certificate resolver" if owner == "uchiva/uchiva" && annotations["traefik.ingress.kubernetes.io/router.tls.certresolver"] != "letsencrypt"
      hosts = rules.map { |rule| rule.fetch('host') }
      tls_hosts = spec.fetch('tls', []).flat_map { |tls| tls.fetch('hosts', []) }
      abort "TLS host mismatch for #{owner}" unless hosts.sort == tls_hosts.sort
      hosts.each do |hostname|
        abort "Duplicate hostname route: #{hostname} (#{seen[hostname]} and #{owner})" if seen.key?(hostname)
        abort "Unassigned hostname #{hostname} for #{owner}" unless owners[hostname] == owner
        seen[hostname] = owner
      end
    end
    if is_app && kind == 'CronJob'
      spec = manifest.fetch('spec')
      abort "CronJob #{owner} must forbid concurrency" unless spec['concurrencyPolicy'] == 'Forbid'
      job_spec = spec.dig('jobTemplate', 'spec') || {}
      ttl = job_spec['ttlSecondsAfterFinished']
      deadline = job_spec['activeDeadlineSeconds']
      abort "CronJob #{owner} requires bounded TTL and active deadline" unless ttl.is_a?(Integer) && ttl.positive? && deadline.is_a?(Integer) && deadline.positive?
      template = job_spec.fetch('template')
      source = template.fetch('metadata', {}).fetch('annotations', {})['platform.vhonta.dev/source-revision']
      disabled = spec.fetch('suspend', false) == true
      abort "Missing or invalid source revision for #{owner}" unless source&.match?(/\A[0-9a-f]{40}\z/) && (disabled || source != '0' * 40)
      pod = template.fetch('spec')
      pod_sc = pod.fetch('securityContext', {})
      abort "CronJob #{owner} requires restricted pod security context" unless pod['automountServiceAccountToken'] == false && pod_sc['runAsNonRoot'] == true && pod_sc.dig('seccompProfile', 'type') == 'RuntimeDefault'
      validate_containers(pod, path.basename.to_s, owner, disabled)
      (pod.fetch('containers') + pod.fetch('initContainers', [])).each do |container|
        c_sc = container.fetch('securityContext', {})
        abort "CronJob #{owner} requires restricted container security context" unless c_sc['allowPrivilegeEscalation'] == false && c_sc['readOnlyRootFilesystem'] == true && Array(c_sc.dig('capabilities', 'drop')).include?('ALL')
      end
      next
    end
    next unless is_app && kind == 'Deployment'
    deployment = manifest.fetch('spec')
    template = deployment.fetch('template')
    source = template.fetch('metadata').fetch('annotations', {})['platform.vhonta.dev/source-revision']
    disabled = deployment.fetch('replicas', 1).zero?
    abort "Missing or invalid source revision for #{owner}" unless source&.match?(/\A[0-9a-f]{40}\z/) && (disabled || source != '0' * 40)
    pod = template.fetch('spec')
    validate_containers(pod, path.basename.to_s, owner, disabled)
    abort "Missing readiness or liveness probe for #{owner}" unless pod.fetch('containers').all? { |container| container.key?('readinessProbe') && container.key?('livenessProbe') }
  end
end
puts 'GitOps manifests, hostname ownership, digest pins and resource contracts passed.'
