#!/bin/bash
#
# Experimental Docker per-tenant runtime and provisioning helpers.
# Sourced by action_deploy_undeploy.sh, action_suspend_unsuspend.sh,
# action_customurl_instance.sh and action_upgrade_instance.sh when
# deploymentmode=docker.
#
# Shared steps stay in the action scripts: DNS (BIND), MariaDB, cron,
# cliafter, and instance/database archiving.
#
# Suspend, unsuspend, rename and custom URL swap Docker vhosts and manage the
# tenant container lifecycle. Maintenance keeps the container running so the
# support user-agent bypass can still reach the application.
#
# Optional dockermailrelay= writes MAILER_DSN (and SMTP_HOST/SMTP_PORT when the
# relay is a host) into the tenant .env so mail does not depend on phpsendmail
# UID quotas. tenant_status reports container running/health for
# sellyoursaas-<fqn> and does not require Dolibarr documents/install.lock.

# Functions below are the public API called by the action scripts.
# Caller scripts assign the globals used here (mode, osusername, fqn, ...).
# shellcheck disable=SC2154

# Internal helpers -----------------------------------------------------------

docker_conf_get() {
	local key="$1"
	local default="${2-}"
	local val=""
	if [[ -f /etc/sellyoursaas.conf ]]; then
		val=$(grep "^${key}=" /etc/sellyoursaas.conf | tail -n 1 | cut -d '=' -f 2-)
	fi
	if [[ -z "$val" ]]; then
		val="$default"
	fi
	printf '%s' "$val"
}

docker_fail() {
	local message="$1"
	local code="${2:-28}"
	echo "$message" 1>&2
	if [[ -n "${EMAILTO-}" && -n "${EMAILFROM-}" ]] && command -v mail >/dev/null 2>&1; then
		echo "Failed to ${mode:-docker} instance ${fqn:-unknown} with: $message" | mail -aFrom:"$EMAILFROM" -s "[Alert] Pb in docker deployment" "$EMAILTO" || true
	fi
	exit "$code"
}

docker_is_safe_token() {
	local value="$1"
	local pattern="$2"
	[[ "$value" =~ $pattern ]]
}

docker_has_newline() {
	local value="$1"
	[[ "$value" == *$'\n'* || "$value" == *$'\r'* ]]
}

docker_load_runtime_config() {
	local requireimage="${1:-1}"
	dockerimage=$(docker_conf_get dockerimage "")
	dockerportbase=$(docker_conf_get dockerportbase "20000")
	dockernetwork=$(docker_conf_get dockernetwork "sellyoursaas")
	dockerengine=$(docker_conf_get dockerengine "docker")

	if [[ "$requireimage" == "1" ]]; then
		if [[ -z "$dockerimage" ]]; then
			docker_fail "dockerimage is empty in /etc/sellyoursaas.conf" 28
		fi
		if ! docker_is_safe_token "$dockerimage" '^[a-zA-Z0-9][a-zA-Z0-9._/:@-]*$'; then
			docker_fail "Invalid dockerimage value in /etc/sellyoursaas.conf" 28
		fi
		if [[ "$dockerimage" != *:* && "$dockerimage" != *@* ]]; then
			docker_fail "dockerimage must be a pinned tag or digest, not an untagged name" 28
		fi
		if [[ "$dockerimage" == *:latest ]]; then
			docker_fail "dockerimage must not use the floating latest tag" 28
		fi
	fi

	if ! docker_is_safe_token "$dockerportbase" '^[0-9]+$'; then
		docker_fail "Invalid dockerportbase '$dockerportbase' in /etc/sellyoursaas.conf" 28
	fi
	if (( dockerportbase < 1024 || dockerportbase > 65535 )); then
		docker_fail "dockerportbase must be between 1024 and 65535" 28
	fi

	if ! docker_is_safe_token "$dockernetwork" '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$'; then
		docker_fail "Invalid dockernetwork '$dockernetwork' in /etc/sellyoursaas.conf" 28
	fi

	if [[ "$dockerengine" != "docker" && "$dockerengine" != "podman" ]]; then
		docker_fail "dockerengine must be docker or podman" 28
	fi
	if ! command -v "$dockerengine" >/dev/null 2>&1; then
		docker_fail "Container engine '$dockerengine' was not found in PATH" 28
	fi
}

docker_validate_tenant_identity() {
	if ! docker_is_safe_token "${osusername-}" '^osu[a-z0-9]+$'; then
		docker_fail "Invalid osusername for Docker deployment" 2
	fi
	if ! docker_is_safe_token "${dbname-}" '^[A-Za-z0-9_]+$'; then
		docker_fail "Invalid dbname for Docker deployment" 6
	fi
	if ! docker_is_safe_token "${instancename-}" '^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$'; then
		docker_fail "Invalid instancename for Docker deployment" 4
	fi
	if ! docker_is_safe_token "${domainname-}" '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$'; then
		docker_fail "Invalid domainname for Docker deployment" 5
	fi
	if [[ "${domainname-}" == *..* ]]; then
		docker_fail "Invalid domainname for Docker deployment" 5
	fi
	if ! docker_is_safe_token "${fqn-}" '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$'; then
		docker_fail "Invalid fqn for Docker deployment" 5
	fi
	if [[ "${fqn-}" == *..* ]]; then
		docker_fail "Invalid fqn for Docker deployment" 5
	fi
	if [[ "${targetdir-}" != /* || "${targetdir-}" == *..* ]]; then
		docker_fail "Invalid targetdir for Docker deployment" 28
	fi
	if docker_has_newline "${dbusername-}" || docker_has_newline "${dbpassword-}" || docker_has_newline "${dbname-}"; then
		docker_fail "Database credentials contain invalid newline characters" 9
	fi
	if [[ -n "${customurl-}" ]] && ! docker_is_safe_token "$customurl" '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$'; then
		docker_fail "Invalid customurl for Docker deployment" 28
	fi
	if [[ -n "${customurl-}" && "${customurl-}" == *..* ]]; then
		docker_fail "Invalid customurl for Docker deployment" 28
	fi
	if [[ "${mode-}" == "rename" && -n "${fqnold-}" && "${fqnold-}" != "-.-" ]]; then
		if ! docker_is_safe_token "$fqnold" '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$'; then
			docker_fail "Invalid old fqn for Docker rename" 5
		fi
		if [[ "$fqnold" == *..* ]]; then
			docker_fail "Invalid old fqn for Docker rename" 5
		fi
	fi
}

docker_container_name() {
	printf 'sellyoursaas-%s' "$fqn"
}

docker_state_dir() {
	printf '%s/.sellyoursaas' "$instancedir"
}

docker_port_file() {
	printf '%s/docker-port' "$(docker_state_dir)"
}

docker_select_templates() {
	local templateroot
	if [[ -n "${templatesdir-}" ]]; then
		templateroot="$templatesdir"
	else
		templateroot="${scriptdir}/templates"
	fi
	export vhostfile="$templateroot/vhostHttps-docker-sellyoursaas.template"
	export vhostfilesuspended="$templateroot/vhostHttps-docker-sellyoursaas-suspended.template"
	export vhostfilemaintenance="$templateroot/vhostHttps-docker-sellyoursaas-maintenance.template"
}

docker_prepare_runtime() {
	local requireimage="${1:-1}"
	docker_load_runtime_config "$requireimage"
	docker_validate_tenant_identity
	docker_select_templates
	instancedir="$targetdir/$osusername/$dbname"
	containername=$(docker_container_name)
}

docker_ensure_network() {
	if "$dockerengine" network inspect "$dockernetwork" >/dev/null 2>&1; then
		return 0
	fi
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Create container network $dockernetwork"
	if ! "$dockerengine" network create "$dockernetwork"; then
		docker_fail "Failed to create container network $dockernetwork" 28
	fi
}

docker_port_is_claimed() {
	local port="$1"
	local candidate
	local otherfile
	local otherport

	if command -v ss >/dev/null 2>&1; then
		if ss -ltn | grep -qE ":${port}[[:space:]]"; then
			return 0
		fi
	elif command -v netstat >/dev/null 2>&1; then
		if netstat -ltn | grep -qE ":${port}[[:space:]]"; then
			return 0
		fi
	fi

	if [[ -d "$targetdir" ]]; then
		for otherfile in "$targetdir"/*/*/.sellyoursaas/docker-port; do
			[[ -f "$otherfile" ]] || continue
			[[ "$otherfile" == "$(docker_port_file)" ]] && continue
			otherport=$(tr -d '[:space:]' < "$otherfile")
			if [[ "$otherport" == "$port" ]]; then
				return 0
			fi
		done
	fi

	candidate=$("$dockerengine" ps -a --format '{{.Names}} {{.Ports}}' 2>/dev/null || true)
	if printf '%s\n' "$candidate" | grep -qE "127\\.0\\.0\\.1:${port}->"; then
		if ! printf '%s\n' "$candidate" | grep -qE "^${containername}[[:space:]].*127\\.0\\.0\\.1:${port}->"; then
			return 0
		fi
	fi
	return 1
}

docker_hash_fqn() {
	printf '%s' "$fqn" | cksum | awk '{print $1}'
}

docker_allocate_port() {
	local portfile
	local persisted=""
	local span
	local hash
	local preferred
	local offset
	local candidate
	local attempts=0

	mkdir -p "$(docker_state_dir)"
	portfile=$(docker_port_file)
	if [[ -f "$portfile" ]]; then
		persisted=$(tr -d '[:space:]' < "$portfile")
		if docker_is_safe_token "$persisted" '^[0-9]+$' && (( persisted >= dockerportbase && persisted <= 65535 )); then
			dockerport="$persisted"
			echo "$(date +'%Y-%m-%d %H:%M:%S') Reuse persisted Docker port $dockerport for $fqn"
			return 0
		fi
	fi

	span=$((65535 - dockerportbase + 1))
	hash=$(docker_hash_fqn)
	preferred=$((dockerportbase + (hash % span)))
	offset=0
	while (( attempts < span )); do
		candidate=$((dockerportbase + ((preferred - dockerportbase + offset) % span)))
		if ! docker_port_is_claimed "$candidate"; then
			dockerport="$candidate"
			printf '%s\n' "$dockerport" > "$portfile"
			chmod 600 "$portfile"
			echo "$(date +'%Y-%m-%d %H:%M:%S') Allocated Docker port $dockerport for $fqn"
			return 0
		fi
		offset=$((offset + 1))
		attempts=$((attempts + 1))
	done
	docker_fail "Unable to allocate a free Docker port starting from $dockerportbase" 28
}

docker_load_persisted_port() {
	local portfile
	local persisted
	portfile=$(docker_port_file)
	if [[ ! -f "$portfile" ]]; then
		docker_fail "Persisted Docker port not found in $portfile" 28
	fi
	persisted=$(tr -d '[:space:]' < "$portfile")
	if ! docker_is_safe_token "$persisted" '^[0-9]+$' || (( persisted < 1 || persisted > 65535 )); then
		docker_fail "Persisted Docker port is invalid" 28
	fi
	dockerport="$persisted"
}

docker_database_endpoint() {
	local host
	local port
	host=$(docker_conf_get databasehostdeployment "localhost")
	port=$(docker_conf_get databaseportdeployment "")
	if [[ -z "$port" ]]; then
		port="${dbport:-3306}"
	fi
	if ! docker_is_safe_token "$host" '^[A-Za-z0-9._:-]+$'; then
		docker_fail "Invalid databasehostdeployment for Docker deployment" 10
	fi
	if ! docker_is_safe_token "$port" '^[0-9]+$' || (( port < 1 || port > 65535 )); then
		docker_fail "Invalid database port for Docker deployment" 7
	fi
	dockerdbhost="$host"
	dockerdbport="$port"
	dockerneedhostgateway=0
	if [[ "$host" == "localhost" || "$host" == "127.0.0.1" ]]; then
		dockerdbhost="host.docker.internal"
		dockerneedhostgateway=1
	fi
}

docker_generate_app_secret() {
	if command -v openssl >/dev/null 2>&1; then
		openssl rand -hex 32
	else
		tr -dc 'a-f0-9' < /dev/urandom | head -c 64
		echo
	fi
}

docker_existing_app_secret() {
	local envfile="$instancedir/.env"
	local secret=""
	if [[ -f "$envfile" ]]; then
		secret=$(grep '^APP_SECRET=' "$envfile" | tail -n 1 | cut -d '=' -f 2-)
	fi
	if [[ -n "$secret" ]] && ! docker_has_newline "$secret"; then
		printf '%s' "$secret"
	fi
}

docker_load_mail_relay() {
	local rest
	local hostport
	local host
	local port

	dockermailrelay=$(docker_conf_get dockermailrelay "")
	dockermailerdns=""
	docker_smtphost=""
	docker_smtpport=""

	if [[ -z "$dockermailrelay" ]]; then
		return 0
	fi
	if docker_has_newline "$dockermailrelay" || [[ "$dockermailrelay" =~ [[:space:]] ]]; then
		docker_fail "dockermailrelay contains invalid whitespace" 28
	fi
	if ! docker_is_safe_token "$dockermailrelay" '^[A-Za-z0-9._:/@%+=,?&-]+$'; then
		docker_fail "Invalid dockermailrelay value in /etc/sellyoursaas.conf" 28
	fi

	if [[ "$dockermailrelay" == smtp://* || "$dockermailrelay" == smtps://* ]]; then
		dockermailerdns="$dockermailrelay"
		rest="${dockermailrelay#*://}"
		rest="${rest%%\?*}"
		hostport="${rest##*@}"
		host="${hostport%%:*}"
		if [[ "$hostport" == *:* ]]; then
			port="${hostport##*:}"
		elif [[ "$dockermailrelay" == smtps://* ]]; then
			port="465"
		else
			port="25"
		fi
		if ! docker_is_safe_token "$host" '^[A-Za-z0-9._-]+$' || ! docker_is_safe_token "$port" '^[0-9]+$' || (( port < 1 || port > 65535 )); then
			docker_fail "Invalid dockermailrelay SMTP endpoint in /etc/sellyoursaas.conf" 28
		fi
		docker_smtphost="$host"
		docker_smtpport="$port"
		return 0
	fi

	if [[ "$dockermailrelay" == sendmail://* || "$dockermailrelay" == native://* ]]; then
		dockermailerdns="$dockermailrelay"
		return 0
	fi

	if [[ "$dockermailrelay" == *://* ]]; then
		docker_fail "dockermailrelay DSN must use smtp, smtps, sendmail or native" 28
	fi

	host="$dockermailrelay"
	port="25"
	if [[ "$dockermailrelay" == *:* ]]; then
		host="${dockermailrelay%%:*}"
		port="${dockermailrelay##*:}"
	fi
	if ! docker_is_safe_token "$host" '^[A-Za-z0-9._-]+$' || ! docker_is_safe_token "$port" '^[0-9]+$' || (( port < 1 || port > 65535 )); then
		docker_fail "Invalid dockermailrelay host relay in /etc/sellyoursaas.conf" 28
	fi
	docker_smtphost="$host"
	docker_smtpport="$port"
	dockermailerdns="smtp://${host}:${port}"
}

docker_append_mail_env() {
	if [[ -z "${dockermailerdns-}" ]]; then
		return 0
	fi
	printf 'MAILER_DSN=%s\n' "$dockermailerdns"
	if [[ -n "${docker_smtphost-}" ]]; then
		printf 'SMTP_HOST=%s\n' "$docker_smtphost"
		printf 'SMTP_PORT=%s\n' "$docker_smtpport"
	fi
}

docker_sync_mail_relay_env() {
	local envfile="$instancedir/.env"
	local tmpfile
	local line

	docker_load_mail_relay
	if [[ -z "${dockermailrelay-}" ]]; then
		return 0
	fi
	if [[ ! -f "$envfile" ]]; then
		docker_write_env_file
		return 0
	fi

	tmpfile=$(mktemp)
	while IFS= read -r line || [[ -n "$line" ]]; do
		if [[ "$line" == MAILER_DSN=* || "$line" == SMTP_HOST=* || "$line" == SMTP_PORT=* ]]; then
			continue
		fi
		printf '%s\n' "$line"
	done < "$envfile" > "$tmpfile"
	docker_append_mail_env >> "$tmpfile"
	mv -f "$tmpfile" "$envfile"
	chown "$osusername:$osusername" "$envfile"
	chmod 600 "$envfile"
	echo "$(date +'%Y-%m-%d %H:%M:%S') Updated mail relay settings in $envfile"
}

docker_write_env_file() {
	local envfile="$instancedir/.env"
	local appsecret
	local trustedhosts
	local tmpfile

	docker_database_endpoint
	docker_load_mail_relay
	appsecret=$(docker_existing_app_secret)
	if [[ -z "$appsecret" ]]; then
		appsecret=$(docker_generate_app_secret)
	fi
	trustedhosts="$fqn"
	if [[ -n "${customurl-}" ]]; then
		trustedhosts="$trustedhosts,$customurl"
	fi

	tmpfile=$(mktemp)
	{
		printf 'APP_ENV=prod\n'
		printf 'APP_SECRET=%s\n' "$appsecret"
		printf 'DATABASE_HOST=%s\n' "$dockerdbhost"
		printf 'DATABASE_PORT=%s\n' "$dockerdbport"
		printf 'DATABASE_NAME=%s\n' "$dbname"
		printf 'DATABASE_USER=%s\n' "$dbusername"
		printf 'DATABASE_PASSWORD=%s\n' "$dbpassword"
		printf 'TRUSTED_PROXIES=%s\n' "127.0.0.1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16"
		printf 'SYMFONY_TRUSTED_HOSTS=%s\n' "$trustedhosts"
		docker_append_mail_env
	} > "$tmpfile"
	mv -f "$tmpfile" "$envfile"
	chown "$osusername:$osusername" "$envfile"
	chmod 600 "$envfile"
	echo "$(date +'%Y-%m-%d %H:%M:%S') Wrote restricted tenant env file $envfile"
}

docker_container_exists() {
	"$dockerengine" inspect "$containername" >/dev/null 2>&1
}

docker_named_container_exists() {
	local name="$1"
	"$dockerengine" inspect "$name" >/dev/null 2>&1
}

docker_container_running() {
	local state
	state=$("$dockerengine" inspect -f '{{.State.Running}}' "$containername" 2>/dev/null || true)
	[[ "$state" == "true" ]]
}

docker_stop_container() {
	if ! docker_container_exists; then
		echo "Container $containername is not present"
		return 0
	fi
	if ! docker_container_running; then
		echo "Container $containername is already stopped"
		return 0
	fi
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Stop container $containername"
	if ! "$dockerengine" stop "$containername" >/dev/null; then
		docker_fail "Failed to stop container $containername" 28
	fi
}

docker_start_container() {
	if ! docker_container_exists; then
		docker_fail "Container $containername not found" 28
	fi
	if docker_container_running; then
		echo "Container $containername is already running"
		return 0
	fi
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Start container $containername"
	if ! "$dockerengine" start "$containername" >/dev/null; then
		docker_fail "Failed to start container $containername" 28
	fi
}

docker_restart_container_if_running() {
	if docker_container_exists && docker_container_running; then
		echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Restart container $containername to reload tenant env"
		if ! "$dockerengine" restart "$containername" >/dev/null; then
			docker_fail "Failed to restart container $containername" 28
		fi
	fi
}

docker_ensure_container_running() {
	if docker_container_exists; then
		docker_start_container
		return 0
	fi
	echo "$(date +'%Y-%m-%d %H:%M:%S') Container $containername is missing; recreate it from the pinned image"
	docker_load_runtime_config 1
	docker_ensure_network
	docker_pull_image
	if [[ ! -f "$instancedir/.env" ]]; then
		docker_write_env_file
	else
		docker_database_endpoint
	fi
	docker_run_container
}

docker_rename_container() {
	local oldname="$1"
	local newname="$2"

	if [[ "$oldname" == "$newname" ]]; then
		return 0
	fi
	if docker_named_container_exists "$newname"; then
		if docker_named_container_exists "$oldname"; then
			docker_fail "Cannot rename container $oldname: $newname already exists" 80
		fi
		echo "Container $newname already exists; skip rename from $oldname"
		containername="$newname"
		return 0
	fi
	if ! docker_named_container_exists "$oldname"; then
		echo "Container $oldname is not present; skip rename to $newname"
		containername="$newname"
		return 0
	fi
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Rename container $oldname to $newname"
	if ! "$dockerengine" rename "$oldname" "$newname"; then
		docker_fail "Failed to rename container $oldname to $newname" 28
	fi
	containername="$newname"
}

docker_remove_container() {
	docker_stop_container
	if docker_container_exists; then
		echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Remove container $containername"
		if ! "$dockerengine" rm -f "$containername"; then
			docker_fail "Failed to remove container $containername" 28
		fi
	fi
}

docker_pull_image() {
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Pull pinned image $dockerimage"
	if ! "$dockerengine" pull "$dockerimage"; then
		docker_fail "Failed to pull dockerimage $dockerimage" 28
	fi
}

docker_run_container() {
	local envfile="$instancedir/.env"
	local -a runargs

	if [[ ! -f "$envfile" ]]; then
		docker_fail "Tenant env file $envfile is missing" 28
	fi
	if [[ ! -d "$instancedir" ]]; then
		docker_fail "Tenant directory $instancedir is missing" 28
	fi

	docker_remove_container

	runargs=(
		run -d
		--name "$containername"
		--restart unless-stopped
		--network "$dockernetwork"
		--label "sellyoursaas.osu=$osusername"
		--label "sellyoursaas.db=$dbname"
		--label "sellyoursaas.fqn=$fqn"
		-p "127.0.0.1:${dockerport}:80"
		-v "${instancedir}:/var/lib/chamilo"
		--env-file "$envfile"
	)
	if (( dockerneedhostgateway == 1 )); then
		runargs+=(--add-host "host.docker.internal:host-gateway")
	fi
	runargs+=("$dockerimage")

	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Start container $containername on 127.0.0.1:$dockerport"
	if ! "$dockerengine" "${runargs[@]}"; then
		docker_fail "Failed to start container $containername" 28
	fi
}

docker_sed_vhost() {
	local template="$1"
	local dest="$2"
	local servername="$3"
	local aliases="$4"
	local certcrt="$5"
	local certkey="$6"
	local certintermediate="$7"

	if [[ ! -f "$template" ]]; then
		docker_fail "Docker vhost template $template not found" 28
	fi
	sed -e "s;__webAppDomain__;${servername};g" \
		-e "s;__webAppAliases__;${aliases};g" \
		-e "s;__webAppLogName__;${instancename};g" \
		-e "s;__webSSLCertificateCRT__;${certcrt};g" \
		-e "s;__webSSLCertificateKEY__;${certkey};g" \
		-e "s;__webSSLCertificateIntermediate__;${certintermediate};g" \
		-e "s;__webAdminEmail__;${EMAILFROM};g" \
		-e "s;__osUsername__;${osusername};g" \
		-e "s;__osGroupname__;${osusername};g" \
		-e "s;__osUserPath__;${targetdir}/${osusername}/${dbname};g" \
		-e "s;__VirtualHostHead__;${VIRTUALHOSTHEADFORSED};g" \
		-e "s;__AllowOverride__;${ALLOWOVERRIDE};g" \
		-e "s;__IncludeFromContract__;${INCLUDEFROMCONTRACT};g" \
		-e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;${SELLYOURSAAS_LOGIN_FOR_SUPPORT};g" \
		-e "s;#ErrorLog;${ErrorLog};g" \
		-e "s;__webMyAccount__;${SELLYOURSAAS_ACCOUNT_URL};g" \
		-e "s;__phpversion__;${phpversion};g" \
		-e "s;__fqn__;${fqn};g" \
		-e "s;__instancename__;${instancename};g" \
		-e "s;__localip__;${localip};g" \
		-e "s;__webAppPath__;${instancedir};g" \
		-e "s;__dockerPort__;${dockerport};g" \
		"$template" > "$dest"
}

docker_reload_apache() {
	local failmail="$1"
	echo /usr/sbin/apache2ctl configtest
	if ! /usr/sbin/apache2ctl configtest; then
		echo "Error when running apache2ctl configtest. We remove the new created virtual host /etc/apache2/sellyoursaas-online/$fqn...conf to hope to restore configtest ok."
		rm -f "/etc/apache2/sellyoursaas-online/$fqn.conf"
		rm -f "/etc/apache2/sellyoursaas-online/$fqn.custom.conf"
		rm -f /etc/apache2/sellyoursaas-online/"$fqn".website*.conf
		docker_fail "$failmail: Error when running apache2ctl configtest" 19
	fi
	if [[ "x${apachereload-}" != "xnoapachereload" ]]; then
		echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Apache tasks finished. We can launch service apache2 reload."
		if ! service apache2 reload; then
			docker_fail "$failmail: Error when running service apache2 reload" 20
		fi
		sleep 1
	else
		echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Apache tasks finished. But we do not reload apache2 now to reduce reloading."
	fi
}

docker_trusted_hosts_value() {
	local trustedhosts="$fqn"
	if [[ -n "${customurl-}" ]]; then
		trustedhosts="$trustedhosts,$customurl"
	fi
	printf '%s' "$trustedhosts"
}

docker_update_trusted_hosts() {
	local envfile="$instancedir/.env"
	local trustedhosts
	local tmpfile
	local line
	local replaced=0

	trustedhosts=$(docker_trusted_hosts_value)
	if [[ ! -f "$envfile" ]]; then
		docker_write_env_file
		return 0
	fi

	tmpfile=$(mktemp)
	while IFS= read -r line || [[ -n "$line" ]]; do
		if [[ "$line" == SYMFONY_TRUSTED_HOSTS=* ]]; then
			printf 'SYMFONY_TRUSTED_HOSTS=%s\n' "$trustedhosts"
			replaced=1
		else
			printf '%s\n' "$line"
		fi
	done < "$envfile" > "$tmpfile"
	if (( replaced == 0 )); then
		printf 'SYMFONY_TRUSTED_HOSTS=%s\n' "$trustedhosts" >> "$tmpfile"
	fi
	mv -f "$tmpfile" "$envfile"
	chown "$osusername:$osusername" "$envfile"
	chmod 600 "$envfile"
	echo "$(date +'%Y-%m-%d %H:%M:%S') Updated SYMFONY_TRUSTED_HOSTS in $envfile"
}

docker_copy_custom_cert_file() {
	local src="$1"
	local dest="$2"
	local fallback="$3"
	if [[ ! -e "$dest" ]]; then
		echo "$(date +'%Y-%m-%d %H:%M:%S') cp -pn $src to $dest"
		cp -pn "$src" "$dest"
		if [[ ! -e "$dest" ]]; then
			echo "Previous cp not valid, so we create it from $fallback"
			echo "ln -fs $fallback $dest"
			ln -fs "$fallback" "$dest"
		fi
	fi
}

docker_resolve_custom_certs() {
	local pathforcertifmaster="/home/admin/wwwroot/dolibarr_documents/sellyoursaas/crt"
	local pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"

	echo "$(date +'%Y-%m-%d %H:%M:%S') Check that SSL files for $fqn.custom exists and reuse them if present (CERTIFFORCUSTOMDOMAIN=${CERTIFFORCUSTOMDOMAIN-})"
	if [[ "x${CERTIFFORCUSTOMDOMAIN-}" != "x" ]]; then
		mkdir -p "$pathforcertiflocal"
		export webCustomSSLCertificateCRT=$CERTIFFORCUSTOMDOMAIN.crt
		export webCustomSSLCertificateKEY=$CERTIFFORCUSTOMDOMAIN.key
		export webCustomSSLCertificateIntermediate=$CERTIFFORCUSTOMDOMAIN-intermediate.crt

		docker_copy_custom_cert_file "$pathforcertifmaster/$webCustomSSLCertificateCRT" "$pathforcertiflocal/$webCustomSSLCertificateCRT" "/etc/apache2/$webSSLCertificateCRT"
		docker_copy_custom_cert_file "$pathforcertifmaster/$webCustomSSLCertificateKEY" "$pathforcertiflocal/$webCustomSSLCertificateKEY" "/etc/apache2/$webSSLCertificateKEY"
		docker_copy_custom_cert_file "$pathforcertifmaster/$webCustomSSLCertificateIntermediate" "$pathforcertiflocal/$webCustomSSLCertificateIntermediate" "/etc/apache2/$webSSLCertificateIntermediate"

		echo "$(date +'%Y-%m-%d %H:%M:%S') chown -R admin:www-data $pathforcertiflocal/"
		chown -R admin:www-data "$pathforcertiflocal/" || true

		if [[ -e "$pathforcertiflocal/$webCustomSSLCertificateCRT" && ! -e "/etc/apache2/$webCustomSSLCertificateCRT" ]]; then
			ln -fs "$pathforcertiflocal/$webCustomSSLCertificateCRT" "/etc/apache2/$webCustomSSLCertificateCRT"
		fi
		if [[ -e "$pathforcertiflocal/$webCustomSSLCertificateKEY" && ! -e "/etc/apache2/$webCustomSSLCertificateKEY" ]]; then
			ln -fs "$pathforcertiflocal/$webCustomSSLCertificateKEY" "/etc/apache2/$webCustomSSLCertificateKEY"
		fi
		if [[ -e "$pathforcertiflocal/$webCustomSSLCertificateIntermediate" && ! -e "/etc/apache2/$webCustomSSLCertificateIntermediate" ]]; then
			ln -fs "$pathforcertiflocal/$webCustomSSLCertificateIntermediate" "/etc/apache2/$webCustomSSLCertificateIntermediate"
		fi
	elif [[ ! -e "/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt" ]]; then
		export webCustomSSLCertificateCRT="/etc/apache2/$webSSLCertificateCRT"
		export webCustomSSLCertificateKEY="/etc/apache2/$webSSLCertificateKEY"
		export webCustomSSLCertificateIntermediate="/etc/apache2/$webSSLCertificateIntermediate"
		export CERTIFFORCUSTOMDOMAIN="with.sellyoursaas.com"
	else
		export webCustomSSLCertificateCRT=/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt
		export webCustomSSLCertificateKEY=/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.key
		export webCustomSSLCertificateIntermediate=/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom-intermediate.crt
		export CERTIFFORCUSTOMDOMAIN="$fqn-custom"
	fi
	echo "We will use the certificate file webCustomSSLCertificateCRT=$webCustomSSLCertificateCRT (CERTIFFORCUSTOMDOMAIN=$CERTIFFORCUSTOMDOMAIN)"
}

docker_write_vhost() {
	local template="$1"
	local dest="$2"
	local servername="$3"
	local aliases="$4"
	local certcrt="$5"
	local certkey="$6"
	local certintermediate="$7"

	if [[ -s "$dest" ]]; then
		echo "$(date +'%Y-%m-%d %H:%M:%S') Apache conf $dest already exists, we delete it since it may be a file from an old instance with same name"
		rm -f "$dest"
	fi
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Create apache conf $dest from $template"
	docker_sed_vhost "$template" "$dest" "$servername" "$aliases" "$certcrt" "$certkey" "$certintermediate"
}

docker_enable_vhost() {
	local conffile="$1"
	echo "Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$conffile /etc/apache2/sellyoursaas-online"
	ln -fs "/etc/apache2/sellyoursaas-available/$conffile" /etc/apache2/sellyoursaas-online
}

docker_install_standard_vhost() {
	local template="$1"
	docker_write_vhost "$template" "/etc/apache2/sellyoursaas-available/$fqn.conf" "$instancename.$domainname" "$instancename.$domainname" "$webSSLCertificateCRT" "$webSSLCertificateKEY" "$webSSLCertificateIntermediate"
	docker_enable_vhost "$fqn.conf"
}

docker_install_custom_vhost() {
	local template="$1"
	local certcrt="$2"
	local certkey="$3"
	local certintermediate="$4"

	rm -f "/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
	rm -f "/etc/apache2/sellyoursaas-online/$fqn.custom.conf"
	docker_write_vhost "$template" "/etc/apache2/sellyoursaas-available/$fqn.custom.conf" "$customurl" "$customurl" "$certcrt" "$certkey" "$certintermediate"
	docker_enable_vhost "$fqn.custom.conf"
}

docker_install_custom_vhost_if_needed() {
	local template="$1"
	if [[ -z "${customurl-}" ]]; then
		rm -f "/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
		rm -f "/etc/apache2/sellyoursaas-online/$fqn.custom.conf"
		return 0
	fi
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Create apache custom conf for $customurl from $template"
	docker_resolve_custom_certs
	docker_install_custom_vhost "$template" "$webCustomSSLCertificateCRT" "$webCustomSSLCertificateKEY" "$webCustomSSLCertificateIntermediate"
}

docker_remove_vhosts_for_fqn() {
	local hostfqn="$1"
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Remove apache conf for $hostfqn"
	rm -f "/etc/apache2/sellyoursaas-online/$hostfqn.conf"
	rm -f "/etc/apache2/sellyoursaas-online/$hostfqn.custom.conf"
	rm -f /etc/apache2/sellyoursaas-online/"$hostfqn".website*.conf
	rm -f "/etc/apache2/sellyoursaas-available/$hostfqn.conf"
	rm -f "/etc/apache2/sellyoursaas-available/$hostfqn.custom.conf"
}

docker_disable_website_vhosts() {
	echo "Remove virtual host for possible virtual host for web sites"
	rm -f /etc/apache2/sellyoursaas-online/"$fqn".website-*.conf
}

docker_restore_website_vhosts() {
	local fic
	echo "Check if we have to enable virtual host for web sites"
	for fic in /etc/apache2/sellyoursaas-available/"$fqn".website-*.conf; do
		[[ -e "$fic" ]] || continue
		echo "Enable conf with ln -fs $fic /etc/apache2/sellyoursaas-online"
		ln -fs "$fic" /etc/apache2/sellyoursaas-online
	done
}

docker_wait_ready() {
	local timeout
	local elapsed=0
	local running
	local health
	local httpcode

	timeout=$(docker_conf_get dockerreadytimeout "60")
	if ! docker_is_safe_token "$timeout" '^[0-9]+$' || (( timeout < 1 || timeout > 600 )); then
		docker_fail "Invalid dockerreadytimeout '$timeout' in /etc/sellyoursaas.conf" 28
	fi

	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Wait for container $containername readiness (timeout ${timeout}s)"
	while (( elapsed < timeout )); do
		running=$("$dockerengine" inspect -f '{{.State.Running}}' "$containername" 2>/dev/null || true)
		if [[ "$running" == "true" ]]; then
			health=$("$dockerengine" inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$containername" 2>/dev/null || true)
			if [[ "$health" == "healthy" ]]; then
				echo "$(date +'%Y-%m-%d %H:%M:%S') Container $containername is healthy"
				return 0
			fi
			if [[ "$health" == "unhealthy" ]]; then
				docker_fail "Container $containername is unhealthy after upgrade" 28
			fi
			if [[ -z "$health" ]]; then
				if command -v curl >/dev/null 2>&1; then
					httpcode=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:${dockerport}/" || true)
					if [[ "$httpcode" =~ ^[23][0-9][0-9]$ ]]; then
						echo "$(date +'%Y-%m-%d %H:%M:%S') Container $containername answered HTTP $httpcode on 127.0.0.1:$dockerport"
						return 0
					fi
				else
					echo "$(date +'%Y-%m-%d %H:%M:%S') Container $containername is running"
					return 0
				fi
			fi
		fi
		sleep 1
		elapsed=$((elapsed + 1))
	done
	docker_fail "Container $containername did not become ready within ${timeout}s" 28
}

docker_run_upgrade_cmd() {
	local upgradecmd
	upgradecmd=$(docker_conf_get dockerupgradecmd "")
	if [[ -z "$upgradecmd" ]]; then
		echo "$(date +'%Y-%m-%d %H:%M:%S') dockerupgradecmd is unset; skip post-upgrade migration"
		return 0
	fi
	if docker_has_newline "$upgradecmd"; then
		docker_fail "dockerupgradecmd contains invalid newline characters" 28
	fi
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Run post-upgrade command in $containername"
	if ! "$dockerengine" exec "$containername" sh -c "$upgradecmd"; then
		docker_fail "Post-upgrade command failed in container $containername" 28
	fi
}

# Public API -----------------------------------------------------------------

deploy_prepare_user_and_dirs() {
# Create user and directory, keeping the osu* layout used by backup and disk-usage.

if [[ "$mode" == "deployall" ]]; then

	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Create user $osusername with home into $targetdir/$osusername"

	id -u "$osusername" >/dev/null 2>&1
	notfound=$?
	echo notfound=$notfound

	if [[ $notfound == 0 ]]; then
		echo "$osusername seems to already exists"
	else
		echo "perl -e'print crypt(\"'XXXXXX'\", \"saltsalt\")'"
		passcrypted=$(perl -e 'print crypt("$ARGV[0]", "saltsalt")' "$ospassword")
		echo "useradd -m -d $targetdir/$osusername -p 'YYYYYY' -s '/bin/secureBash' $osusername"
		useradd -m -d "$targetdir/$osusername" -p "$passcrypted" -s '/bin/secureBash' "$osusername"
		if [[ "$?x" != "0x" ]]; then
			echo "Error failed to create user $osusername"
			echo "Failed to deployall instance $instancename.$domainname with: useradd -m -d $targetdir/$osusername -p XXXXXX -s '/bin/secureBash' $osusername" | mail -aFrom:"$EMAILFROM" -s "[Alert] Pb in deployment" "$EMAILTO"
			exit 13
		fi
		chmod -R go-rwx "$targetdir/$osusername"
	fi

	if [[ -d "$targetdir/$osusername" ]]; then
		echo "$targetdir/$osusername exists. good."
	else
		mkdir "$targetdir/$osusername"
		chmod -R go-rwx "$targetdir/$osusername"
	fi

	echo "$(date +'%Y-%m-%d %H:%M:%S') Docker mode skips jailkit; tenant isolation is provided by the container"
fi
}

deploy_remove_logs_and_jail() {
if [[ "$mode" == "undeploy" || "$mode" == "undeployall" ]]; then

	docker_prepare_runtime 0
	# Stop the container before the shared action script archives the instance directory.
	docker_stop_container

	echo rm -f "$targetdir/$osusername/$dbname"/*.log
	rm -f "$targetdir/$osusername/$dbname"/*.log >/dev/null 2>&1
	echo rm -f "$targetdir/$osusername/$dbname"/*.log.*
	rm -f "$targetdir/$osusername/$dbname"/*.log.* >/dev/null 2>&1

	echo "$(date +'%Y-%m-%d %H:%M:%S') Docker mode skips jailkit removal"
fi
}

deploy_instance_files() {
# Deploy files: the application lives in the pinned image. Keep the host instance directory.

if [[ "$mode" == "deploy" || "$mode" == "deployall" || "$mode" == "deployoption" ]]; then

	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Deploy files"

	docker_prepare_runtime

	echo "Create dir for instance = $instancedir"
	mkdir -p "$instancedir"
	mkdir -p "$instancedir/htdocs/.well-known"
	mkdir -p "$(docker_state_dir)"

	echo "$(date +'%Y-%m-%d %H:%M:%S') Docker mode keeps application sources in the image; host dir $instancedir is the bind-mounted tenant volume"
	echo "$(date +'%Y-%m-%d %H:%M:%S') Force permissions and owner on $instancedir"
	chown "$osusername:$osusername" "$targetdir/$osusername"
	chown -R "$osusername:$osusername" "$instancedir"
	# Bind mount must stay writable by the container web user.
	chmod -R a+rwX "$instancedir"
fi
}

undeploy_option_files() {
# Undeploy option files
if [[ "$mode" == "undeployoption" ]]; then
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Undeploy option files"

	echo "$(date +'%Y-%m-%d %H:%M:%S') Uninstall targetdirwithsources1=$targetdirwithsources1"
	if [[ "x$targetdirwithsources1" != "x" ]]; then
		dirtargetdirwithsources1=$(dirname "$targetdirwithsources1")
		nametargetdirwithsources1=$(basename "$dirtargetdirwithsources1")
		if [[ $nametargetdirwithsources1 == "custom" ]]; then
			echo rm -r "$targetdirwithsources1"
			if [[ $testorconfirm == "confirm" ]]; then
				rm -r "$targetdirwithsources1" 2>/dev/null
			fi
		else
			echo "$(date +'%Y-%m-%d %H:%M:%S') Target $targetdirwithsources1 isn't in custom directory so we do not delete"
		fi
	fi

	echo "$(date +'%Y-%m-%d %H:%M:%S') Uninstall targetdirwithsources2=$targetdirwithsources2"
	if [[ "x$targetdirwithsources2" != "x" ]]; then
		dirtargetdirwithsources2=$(dirname "$targetdirwithsources2")
		nametargetdirwithsources2=$(basename "$dirtargetdirwithsources2")
		if [[ $nametargetdirwithsources2 == "custom" ]]; then
			echo rm -r "$targetdirwithsources2"
			if [[ $testorconfirm == "confirm" ]]; then
				rm -r "$targetdirwithsources2" 2>/dev/null
			fi
		else
			echo "$(date +'%Y-%m-%d %H:%M:%S') Target $targetdirwithsources2 isn't in custom directory so we do not delete"
		fi
	fi

	echo "$(date +'%Y-%m-%d %H:%M:%S') Uninstall targetdirwithsources3=$targetdirwithsources3"
	if [[ "x$targetdirwithsources3" != "x" ]]; then
		dirtargetdirwithsources3=$(dirname "$targetdirwithsources3")
		nametargetdirwithsources3=$(basename "$dirtargetdirwithsources3")
		if [[ $nametargetdirwithsources3 == "custom" ]]; then
			echo rm -r "$targetdirwithsources3"
			if [[ $testorconfirm == "confirm" ]]; then
				rm -r "$targetdirwithsources3" 2>/dev/null
			fi
		else
			echo "$(date +'%Y-%m-%d %H:%M:%S') Target $targetdirwithsources3 isn't in custom directory so we do not delete"
		fi
	fi
fi
}

undeploy_instance_config() {
# Undeploy config file

if [[ "$mode" == "undeploy" || "$mode" == "undeployall" ]]; then

	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Undeploy config file $targetfileforconfig1"

	if [[ -s "$targetfileforconfig1" ]]; then
		echo rm -f "$targetfileforconfig1.undeployed"
		echo mv "$targetfileforconfig1" "$targetfileforconfig1.undeployed"
		if [[ $testorconfirm == "confirm" ]]; then
			rm -f "$targetfileforconfig1.undeployed" 2>/dev/null
			mv "$targetfileforconfig1" "$targetfileforconfig1.undeployed"
		fi
	else
		echo "File $targetfileforconfig1 was already removed/archived"
	fi

	if [[ -s "$instancedir/.env" ]]; then
		echo mv "$instancedir/.env" "$instancedir/.env.undeployed"
		if [[ $testorconfirm == "confirm" ]]; then
			rm -f "$instancedir/.env.undeployed" 2>/dev/null
			mv "$instancedir/.env" "$instancedir/.env.undeployed"
		fi
	fi
fi
}

deploy_instance_config() {
# Deploy config file and tenant .env

if [[ "$mode" == "deploy" || "$mode" == "deployall" ]]; then

	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Deploy config file"

	docker_prepare_runtime

	if [[ $targetfileforconfig1 == "-" ]]; then
		echo "No config file to deploy for this service"
	else
		mkdir -p "$(dirname "$targetfileforconfig1")"

		if [[ -s "$targetfileforconfig1" ]]; then
			grep "$dbname" "$targetfileforconfig1" >/dev/null 2>&1
			notfound=$?
			echo notfound=$notfound
			if [[ $notfound == 1 ]]; then
				echo "File $targetfileforconfig1 already exists but content does not include database param. We recreate file."
				echo "rm $targetfileforconfig1"
				if [[ $testorconfirm == "confirm" ]]; then
					rm -f "$targetfileforconfig1"
				fi
				echo "cp $fileforconfig1 $targetfileforconfig1"
				if [[ $testorconfirm == "confirm" ]]; then
					cp "$fileforconfig1" "$targetfileforconfig1"
				fi
			else
				echo "File $targetfileforconfig1 already exists and content includes database parameters. We change nothing."
			fi
		else
			echo "cp $fileforconfig1 $targetfileforconfig1"
			if [[ $testorconfirm == "confirm" ]]; then
				cp "$fileforconfig1" "$targetfileforconfig1"
			fi
		fi
		if [[ -e "$targetfileforconfig1" ]]; then
			chown -R "$osusername:$osusername" "$targetfileforconfig1"
			chmod -R go-rwx "$targetfileforconfig1"
			chmod -R g-s "$targetfileforconfig1"
			chmod -R a-wx "$targetfileforconfig1"
		fi
	fi

	docker_write_env_file
fi
}

deploy_web_vhost() {
# Pull image, allocate port, start container, render Docker reverse-proxy vhost.

if [[ "$mode" == "deploy" || "$mode" == "deployall" ]]; then

	docker_prepare_runtime
	docker_ensure_network
	docker_pull_image
	docker_allocate_port
	if [[ ! -f "$instancedir/.env" ]]; then
		docker_write_env_file
	else
		docker_database_endpoint
	fi
	docker_run_container

	export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.conf"
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Create apache conf $apacheconf from $vhostfile"

	if [[ -s "$apacheconf" ]]; then
		echo "Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
		rm -f "$apacheconf"
	fi

	docker_sed_vhost "$vhostfile" "$apacheconf" "$instancename.$domainname" "$instancename.$domainname" "$webSSLCertificateCRT" "$webSSLCertificateKEY" "$webSSLCertificateIntermediate"

	echo "Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.conf /etc/apache2/sellyoursaas-online"
	ln -fs "/etc/apache2/sellyoursaas-available/$fqn.conf" /etc/apache2/sellyoursaas-online

	rm -f "/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
	rm -f "/etc/apache2/sellyoursaas-online/$fqn.custom.conf"
	if [[ "x${customurl-}" != "x" ]]; then
		echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Create apache custom conf for $customurl from $vhostfile"

		export pathforcertifmaster="/home/admin/wwwroot/dolibarr_documents/sellyoursaas/crt"
		export pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"

		export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
		if [[ -s "$apacheconf" ]]; then
			echo "$(date +'%Y-%m-%d %H:%M:%S') Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
			rm -f "$apacheconf"
		fi

		echo "$(date +'%Y-%m-%d %H:%M:%S') Check that SSL files for $fqn.custom exists and create link to generic certificate files if not"
		if [[ "x${CERTIFFORCUSTOMDOMAIN-}" != "x" ]]; then
			mkdir -p "$pathforcertiflocal"

			export webCustomSSLCertificateCRT=$CERTIFFORCUSTOMDOMAIN.crt
			export webCustomSSLCertificateKEY=$CERTIFFORCUSTOMDOMAIN.key
			export webCustomSSLCertificateIntermediate=$CERTIFFORCUSTOMDOMAIN-intermediate.crt

			if [[ ! -e "$pathforcertiflocal/$webCustomSSLCertificateCRT" ]]; then
				echo "$(date +'%Y-%m-%d %H:%M:%S') cp -pn $pathforcertifmaster/$webCustomSSLCertificateCRT to $pathforcertiflocal/$webCustomSSLCertificateCRT"
				cp -pn "$pathforcertifmaster/$webCustomSSLCertificateCRT" "$pathforcertiflocal/$webCustomSSLCertificateCRT"
				if [[ ! -e "$pathforcertiflocal/$webCustomSSLCertificateCRT" ]]; then
					echo "Previous cp not valid, so we create it from /etc/apache2/$webSSLCertificateCRT"
					echo "ln -fs /etc/apache2/$webSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT"
					ln -fs "/etc/apache2/$webSSLCertificateCRT" "$pathforcertiflocal/$webCustomSSLCertificateCRT"
				fi
			fi
			if [[ ! -e "$pathforcertiflocal/$webCustomSSLCertificateKEY" ]]; then
				echo "$(date +'%Y-%m-%d %H:%M:%S') cp -pn $pathforcertifmaster/$webCustomSSLCertificateKEY to $pathforcertiflocal/$webCustomSSLCertificateKEY"
				cp -pn "$pathforcertifmaster/$webCustomSSLCertificateKEY" "$pathforcertiflocal/$webCustomSSLCertificateKEY"
				if [[ ! -e "$pathforcertiflocal/$webCustomSSLCertificateKEY" ]]; then
					echo "Previous cp not valid, so we create it from /etc/apache2/$webSSLCertificateKEY"
					echo "ln -fs /etc/apache2/$webSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY"
					ln -fs "/etc/apache2/$webSSLCertificateKEY" "$pathforcertiflocal/$webCustomSSLCertificateKEY"
				fi
			fi
			if [[ ! -e "$pathforcertiflocal/$webCustomSSLCertificateIntermediate" ]]; then
				echo "$(date +'%Y-%m-%d %H:%M:%S') cp -pn $pathforcertifmaster/$webCustomSSLCertificateIntermediate to $pathforcertiflocal/$webCustomSSLCertificateIntermediate"
				cp -pn "$pathforcertifmaster/$webCustomSSLCertificateIntermediate" "$pathforcertiflocal/$webCustomSSLCertificateIntermediate"
				if [[ ! -e "$pathforcertiflocal/$webCustomSSLCertificateIntermediate" ]]; then
					echo "Previous cp not valid, so we recreate it from /etc/apache2/$webSSLCertificateIntermediate"
					echo "ln -fs /etc/apache2/$webSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate"
					ln -fs "/etc/apache2/$webSSLCertificateIntermediate" "$pathforcertiflocal/$webCustomSSLCertificateIntermediate"
				fi
			fi

			echo "$(date +'%Y-%m-%d %H:%M:%S') chown -R admin:www-data $pathforcertiflocal/"
			chown -R admin:www-data "$pathforcertiflocal/"

			if [[ -e "$pathforcertiflocal/$webCustomSSLCertificateCRT" && ! -e "/etc/apache2/$webCustomSSLCertificateCRT" ]]; then
				echo "$(date +'%Y-%m-%d %H:%M:%S') ln -fs $pathforcertiflocal/$webCustomSSLCertificateCRT /etc/apache2/$webCustomSSLCertificateCRT"
				ln -fs "$pathforcertiflocal/$webCustomSSLCertificateCRT" "/etc/apache2/$webCustomSSLCertificateCRT"
			fi
			if [[ -e "$pathforcertiflocal/$webCustomSSLCertificateKEY" && ! -e "/etc/apache2/$webCustomSSLCertificateKEY" ]]; then
				echo "$(date +'%Y-%m-%d %H:%M:%S') ln -fs $pathforcertiflocal/$webCustomSSLCertificateKEY /etc/apache2/$webCustomSSLCertificateKEY"
				ln -fs "$pathforcertiflocal/$webCustomSSLCertificateKEY" "/etc/apache2/$webCustomSSLCertificateKEY"
			fi
			if [[ -e "$pathforcertiflocal/$webCustomSSLCertificateIntermediate" && ! -e "/etc/apache2/$webCustomSSLCertificateIntermediate" ]]; then
				echo "$(date +'%Y-%m-%d %H:%M:%S') ln -fs $pathforcertiflocal/$webCustomSSLCertificateIntermediate /etc/apache2/$webCustomSSLCertificateIntermediate"
				ln -fs "$pathforcertiflocal/$webCustomSSLCertificateIntermediate" "/etc/apache2/$webCustomSSLCertificateIntermediate"
			fi
		else
			if [[ ! -e "/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt" ]]; then
				export webCustomSSLCertificateCRT="/etc/apache2/$webSSLCertificateCRT"
				export webCustomSSLCertificateKEY="/etc/apache2/$webSSLCertificateKEY"
				export webCustomSSLCertificateIntermediate="/etc/apache2/$webSSLCertificateIntermediate"
				export CERTIFFORCUSTOMDOMAIN="with.sellyoursaas.com"
			else
				export webCustomSSLCertificateCRT=/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt
				export webCustomSSLCertificateKEY=/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.key
				export webCustomSSLCertificateIntermediate=/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom-intermediate.crt
				export CERTIFFORCUSTOMDOMAIN="$fqn-custom"
			fi
			echo "We will use the certificate file webCustomSSLCertificateCRT=$webCustomSSLCertificateCRT (CERTIFFORCUSTOMDOMAIN=$CERTIFFORCUSTOMDOMAIN)"
		fi

		docker_sed_vhost "$vhostfile" "$apacheconf" "$customurl" "$customurl" "$webCustomSSLCertificateCRT" "$webCustomSSLCertificateKEY" "$webCustomSSLCertificateIntermediate"

		echo "Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online"
		ln -fs "/etc/apache2/sellyoursaas-available/$fqn.custom.conf" /etc/apache2/sellyoursaas-online
	fi

	docker_reload_apache "Failed to deployall instance $instancename.$domainname"
fi
}

undeploy_web_vhost() {
if [[ "$mode" == "undeploy" || "$mode" == "undeployall" ]]; then

	docker_prepare_runtime 0
	docker_remove_container

	export apacheconf="/etc/apache2/sellyoursaas-online/$fqn.conf"
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Remove apache conf $apacheconf"

	if [[ -f "$apacheconf" || -L "$apacheconf" ]]; then
		echo "Disable conf $fqn.conf"
		rm -f "/etc/apache2/sellyoursaas-online/$fqn.conf"

		echo "Disable conf $fqn.custom.conf"
		rm -f "/etc/apache2/sellyoursaas-online/$fqn.custom.conf"

		echo "Disable conf $fqn.website*.conf"
		rm -f /etc/apache2/sellyoursaas-online/"$fqn".website*.conf

		echo "Remove available conf files"
		rm -f "/etc/apache2/sellyoursaas-available/$fqn.conf"
		rm -f "/etc/apache2/sellyoursaas-available/$fqn.custom.conf"

		/usr/sbin/apache2ctl configtest
		if [[ "x$?" != "x0" ]]; then
			echo "Error when running apache2ctl configtest"
			echo "Failed to undeploy or undeployall instance $instancename.$domainname with: Error when running apache2ctl configtest" | mail -aFrom:"$EMAILFROM" -s "[Alert] Pb in undeployment" "$EMAILTO"
			exit 21
		fi

		if [[ "x${apachereload-}" != "xnoapachereload" ]]; then
			echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Apache tasks finished. service apache2 reload."
			if ! service apache2 reload; then
				echo "Error when running service apache2 reload to undeploy instance $instancename.$domainname"
				echo "Failed to undeploy or undeployall instance $instancename.$domainname with: Error when running service apache2 reload" | mail -aFrom:"$EMAILFROM" -s "[Alert] Pb in undeployment" "$EMAILTO"
				exit 24
			fi
		else
			echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Apache tasks finished. But we do not reload apache2 now to reduce reloading."
		fi
	else
		echo "Virtual host $apacheconf seems already disabled"
		if [[ "x${apachereload-}" != "xnoapachereload" ]]; then
			echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Reload apache2 after container removal."
			service apache2 reload || true
		fi
	fi
fi
}

undeploy_remove_os_user() {
# Delete os directory and user + group

if [[ "$mode" == "undeployall" ]]; then

	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Delete user $osusername with home into $targetdir/$osusername and archive it into $archivedir"

	echo crontab -r -u "$osusername"
	crontab -r -u "$osusername"

	echo "deluser --remove-home --backup --backup-to $archivedir/$osusername $osusername"
	if [[ $testorconfirm == "confirm" ]]; then
		deluser --remove-home --backup --backup-to "$archivedir/$osusername" "$osusername"
		chmod -R ug+r "$archivedir/$osusername"/*.bz2
	fi

	echo deluser --group "$osusername"
	if [[ $testorconfirm == "confirm" ]]; then
		deluser --group "$osusername"
	fi

fi
}

deploy_ensure_cert_dir() {
# Create target directory /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt if it does not exists
export pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"
if [[ ! -d $pathforcertiflocal ]]; then
	echo "Create cert directory with mkdir $pathforcertiflocal; chown admin:admin $pathforcertiflocal;"
	mkdir "$pathforcertiflocal"
	chown admin:admin "$pathforcertiflocal"
fi
}

deploy_rename_vhost() {
if [[ "$mode" == "rename" ]]; then
	local oldcontainer
	local renamed=0

	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Rename instance in $targetdir/$osusername/$dbname"

	docker_prepare_runtime 0
	docker_load_persisted_port
	mkdir -p "$instancedir"

	if [[ "$fqnold" != "-.-" ]] && [[ "$fqn" != "$fqnold" ]]; then
		echo "$(date +'%Y-%m-%d %H:%M:%S') ***** For instance in $targetdir/$osusername/$dbname, check if new virtual host $fqn exists"
		if [[ -f "/etc/apache2/sellyoursaas-online/$fqn.conf" ]]; then
			echo "Error failed to rename. New name is already used (found file /etc/apache2/sellyoursaas-online/$fqn.conf)."
			exit 80
		fi
		oldcontainer="sellyoursaas-$fqnold"
		docker_rename_container "$oldcontainer" "$containername"
		renamed=1
	fi

	docker_update_trusted_hosts
	docker_restart_container_if_running

	docker_install_standard_vhost "$vhostfile"
	docker_install_custom_vhost_if_needed "$vhostfile"

	docker_reload_apache "Failed to rename instance $instancename.$domainname"

	if (( renamed == 1 )); then
		echo "$(date +'%Y-%m-%d %H:%M:%S') ***** For instance in $targetdir/$osusername/$dbname, delete old virtual name $fqnold"
		if [[ -f "/etc/apache2/sellyoursaas-online/$fqnold.conf" || -L "/etc/apache2/sellyoursaas-online/$fqnold.conf" ]]; then
			docker_remove_vhosts_for_fqn "$fqnold"
			docker_reload_apache "Failed to delete virtual host with old name instance $instancenameold.$domainnameold"
		else
			echo "Virtual host /etc/apache2/sellyoursaas-online/$fqnold.conf seems already disabled"
			docker_remove_vhosts_for_fqn "$fqnold"
		fi
	fi
fi
}

deploy_suspend_vhost() {
# Suspend
# 'suspend' = change virtual host with a page with a message 'Suspended' and disable cron
# 'suspendmaintenance' = change virtual host with a page with a message 'Offline' and keep cron alive
# 'suspendredirect' = change virtual host with a page with a message 'Offline', will also update the DNS entry

if [[ "$mode" == "suspend" || "$mode" == "suspendmaintenance" || "$mode" == "suspendredirect" ]]; then
	local vhostfiletouse

	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Suspend instance in $targetdir/$osusername/$dbname"

	docker_prepare_runtime 0
	docker_load_persisted_port

	vhostfiletouse="$vhostfilesuspended"
	if [[ "$mode" == "suspendmaintenance" || "$mode" == "suspendredirect" ]]; then
		vhostfiletouse="$vhostfilemaintenance"
	fi

	if [[ "$mode" == "suspend" ]]; then
		docker_stop_container
	else
		# Maintenance still reverse-proxies support traffic to the tenant container.
		docker_ensure_container_running
	fi

	docker_install_standard_vhost "$vhostfiletouse"
	docker_install_custom_vhost_if_needed "$vhostfiletouse"
	docker_disable_website_vhosts
	docker_reload_apache "Failed to suspend instance $instancename.$domainname"
fi
}

deploy_unsuspend_vhost() {
# Unsuspend. Can also be used to force recreation of Virtual host.

if [[ "$mode" == "unsuspend" ]]; then
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Unsuspend instance in $targetdir/$osusername/$dbname"

	docker_prepare_runtime 0
	docker_load_persisted_port
	docker_ensure_container_running

	docker_install_standard_vhost "$vhostfile"
	docker_install_custom_vhost_if_needed "$vhostfile"
	docker_restore_website_vhosts
	docker_reload_apache "Failed to unsuspend instance $instancename.$domainname"
fi
}

deploy_customurl_vhost() {
# Create/Disable Apache virtual host
if [[ "$mode" == "deploycustomurl" ]]; then
	docker_prepare_runtime 0
	docker_load_persisted_port

	if [[ -z "${customurl-}" ]]; then
		echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Remove apache custom conf for $fqn"
		rm -f "/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
		rm -f "/etc/apache2/sellyoursaas-online/$fqn.custom.conf"
		docker_update_trusted_hosts
		docker_restart_container_if_running
		docker_reload_apache "Failed to remove custom URL for instance $instancename.$domainname"
		return 0
	fi

	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Create a new apache conf /etc/apache2/sellyoursaas-available/$fqn.custom.conf from $vhostfile"
	if [[ -n "${webSSLCustomCertificateCRT-}" ]]; then
		docker_install_custom_vhost "$vhostfile" "$webSSLCustomCertificateCRT" "$webSSLCustomCertificateKEY" "$webSSLCustomCertificateIntermediate"
	else
		docker_install_custom_vhost_if_needed "$vhostfile"
	fi

	docker_update_trusted_hosts
	docker_restart_container_if_running
	docker_reload_apache "Failed to deploy custom URL for instance $instancename.$domainname"
fi
}

tenant_upgrade() {
# Upgrade a Docker tenant by recreating the container from the pinned image.

if [[ "$mode" == "upgrade" ]]; then
	echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Upgrade Docker instance $fqn"

	docker_prepare_runtime 1
	if [[ ! -d "$instancedir" ]]; then
		docker_fail "Tenant directory $instancedir is missing" 28
	fi
	docker_load_persisted_port
	docker_ensure_network
	# Pull first so a registry failure leaves the current container running.
	docker_pull_image
	if [[ ! -f "$instancedir/.env" ]]; then
		docker_write_env_file
	else
		docker_database_endpoint
		docker_sync_mail_relay_env
	fi
	docker_run_container
	docker_wait_ready
	docker_run_upgrade_cmd
	# Docker tenants are not required to provide Dolibarr documents/install.lock.
	tenant_status || docker_fail "Container $containername is not healthy after upgrade" 28
fi
}

tenant_status() {
# Inspect running/health status of sellyoursaas-<fqn>.
# Missing Dolibarr documents/install.lock is ignored: that path is not required in Docker mode.

	local running=""
	local health=""
	local status=""
	local exists="false"

	dockerengine=$(docker_conf_get dockerengine "docker")
	if [[ "$dockerengine" != "docker" && "$dockerengine" != "podman" ]]; then
		docker_fail "dockerengine must be docker or podman" 28
	fi
	if ! command -v "$dockerengine" >/dev/null 2>&1; then
		docker_fail "Container engine '$dockerengine' was not found in PATH" 28
	fi
	if ! docker_is_safe_token "${fqn-}" '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$'; then
		docker_fail "Invalid fqn for Docker status" 5
	fi
	if [[ "${fqn-}" == *..* ]]; then
		docker_fail "Invalid fqn for Docker status" 5
	fi
	containername=$(docker_container_name)

	if docker_container_exists; then
		exists="true"
		running=$("$dockerengine" inspect -f '{{.State.Running}}' "$containername" 2>/dev/null || true)
		health=$("$dockerengine" inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$containername" 2>/dev/null || true)
		status=$("$dockerengine" inspect -f '{{.State.Status}}' "$containername" 2>/dev/null || true)
	fi
	if [[ -z "$running" ]]; then
		running="false"
	fi
	if [[ -z "$health" ]]; then
		health="none"
	fi
	if [[ -z "$status" ]]; then
		status="missing"
	fi

	echo "container=$containername"
	echo "exists=$exists"
	echo "running=$running"
	echo "health=$health"
	echo "status=$status"

	if [[ "$exists" != "true" || "$running" != "true" || "$health" == "unhealthy" ]]; then
		return 1
	fi
	return 0
}
