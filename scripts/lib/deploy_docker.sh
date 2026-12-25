#!/bin/bash
#
# Experimental Docker per-tenant runtime and provisioning helpers.
# Sourced by action_deploy_undeploy.sh, action_suspend_unsuspend.sh and
# action_customurl_instance.sh when deploymentmode=docker.
#
# Shared steps stay in the action scripts: DNS (BIND), MariaDB, cron,
# cliafter, and instance/database archiving.
#
# Suspend, unsuspend, rename and custom URL are stubbed until PR 4 of 6.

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

docker_write_env_file() {
	local envfile="$instancedir/.env"
	local appsecret
	local trustedhosts
	local tmpfile

	docker_database_endpoint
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
	} > "$tmpfile"
	mv -f "$tmpfile" "$envfile"
	chown "$osusername:$osusername" "$envfile"
	chmod 600 "$envfile"
	echo "$(date +'%Y-%m-%d %H:%M:%S') Wrote restricted tenant env file $envfile"
}

docker_container_exists() {
	"$dockerengine" inspect "$containername" >/dev/null 2>&1
}

docker_stop_container() {
	if docker_container_exists; then
		echo "$(date +'%Y-%m-%d %H:%M:%S') ***** Stop container $containername"
		"$dockerengine" stop "$containername" >/dev/null || true
	else
		echo "Container $containername is not running"
	fi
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

docker_not_implemented() {
	local action="$1"
	echo "Docker deployment mode: $action is not implemented yet (planned in PR 4 of 6)" 1>&2
	exit 29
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
	docker_not_implemented "rename"
fi
}

deploy_suspend_vhost() {
if [[ "$mode" == "suspend" || "$mode" == "suspendmaintenance" || "$mode" == "suspendredirect" ]]; then
	docker_not_implemented "suspend"
fi
}

deploy_unsuspend_vhost() {
if [[ "$mode" == "unsuspend" ]]; then
	docker_not_implemented "unsuspend"
fi
}

deploy_customurl_vhost() {
if [[ "$mode" == "deploycustomurl" ]]; then
	docker_not_implemented "customurl"
fi
}
