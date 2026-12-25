#!/bin/bash
#
# To use this script with remote ssh (not required when using the remote agent):
# Create a symbolic link to this file .../create_deploy_undeploy.sh into /usr/bin
# Grant adequate permissions (550 mean root and group www-data can read and execute, nobody can write)
# sudo chown root:www-data /usr/bin/create_deploy_undeploy.sh
# sudo chmod 550 /usr/bin/create_deploy_undeploy.sh
# And allow apache to sudo on this script by doing visudo to add line:
#www-data        ALL=(ALL) NOPASSWD: /usr/bin/create_deploy_undeploy.sh
#
# deployall    create user/dir + dns + files + config + apache virtual host + cron + database creation + cli
# deploy       create dns + files + config + apache virtual host + cron + database creation + cli
# deployoption create files + cli
# undeployall  remove user and instance
# undeploy     remove only instance (must be easy to restore) - rest can be done later with clean.sh

export now=`date +'%Y-%m-%d %H:%M:%S'`
export nowfile=`date +'%Y%m%d-%H%M%S'`

echo
echo
echo "####################################### ${0} ${1}"
echo "${0} ${1} ... (other parameters not shown, they contain passwords)"
echo "# user id --------> $(id -u)"
echo "# now ------------> $now"
echo "# PID ------------> ${$}"
echo "# PWD ------------> $PWD"
#echo "# arguments ------> ${@}"
echo "# parent path ----> ${0%/*}"
echo "# realname name --> $(basename $(realpath ${0}))"
echo "# realname dir ---> $(dirname $(realpath ${0}))"

export PID=${$}
export scriptdir=$(dirname $(realpath ${0}))

# possibility to change the directory of vhostfile templates
# possibility to use vhostfile templates associated to php-fpm mode with second priority
templatesdir=`grep '^templatesdir=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
phpfpm=`grep '^phpfpm=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
deploymentmode=$(grep '^deploymentmode=' /etc/sellyoursaas.conf | cut -d '=' -f 2)
if [[ -z "$deploymentmode" ]]; then
	deploymentmode="baremetal"
fi
if [[ ! "$deploymentmode" =~ ^[a-z][a-z0-9_]*$ ]]; then
	echo "Invalid deploymentmode '$deploymentmode' in /etc/sellyoursaas.conf" 1>&2
	exit 28
fi
deploylib="$scriptdir/lib/deploy_${deploymentmode}.sh"
if [[ ! -f "$deploylib" ]]; then
	echo "Unknown deploymentmode '$deploymentmode': library $deploylib not found" 1>&2
	exit 28
fi
# Used by the sourced deployment library (Apache/PHP-FPM templates).
phpversion=`grep '^phpversion=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
export phpversion
# shellcheck source=scripts/lib/deploy_baremetal.sh
# shellcheck disable=SC1091
. "$deploylib"
localip=`grep '^localip=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
# Not always set in /etc/sellyoursaas.conf: an empty value produces "<VirtualHost :443 :80>",
# which apache2ctl configtest refuses, so every vhost reload fails on that server.
if [[ "x$localip" == "x" ]]; then
	localip="*"
fi
if [[ "$deploymentmode" == "docker" ]]; then
	if [[ "x$templatesdir" != "x" ]]; then
		export vhostfile="$templatesdir/vhostHttps-docker-sellyoursaas.template"
		export vhostfilesuspended="$templatesdir/vhostHttps-docker-sellyoursaas-suspended.template"
		export vhostfilemaintenance="$templatesdir/vhostHttps-docker-sellyoursaas-maintenance.template"
	else
		export vhostfile="$scriptdir/templates/vhostHttps-docker-sellyoursaas.template"
		export vhostfilesuspended="$scriptdir/templates/vhostHttps-docker-sellyoursaas-suspended.template"
		export vhostfilemaintenance="$scriptdir/templates/vhostHttps-docker-sellyoursaas-maintenance.template"
	fi
	export fpmpoolfiletemplate="$scriptdir/templates/osuxxx.template"
elif [[ "x$templatesdir" != "x" ]]; then
  if [[ "x$phpfpm" != "x" ]]; then
    export vhostfile="$templatesdir/vhostHttps-phpfpm-sellyoursaas.template"
    export vhostfilesuspended="$templatesdir/vhostHttps-phpfpm-sellyoursaas-suspended.template"
    export vhostfilemaintenance="$templatesdir/vhostHttps-phpfpm-sellyoursaas-maintenance.template"
    export fpmpoolfiletemplate="$templatesdir/phppool-phpfpm.template"
    export fpmservicefiletemplate="$templatesdir/poolservice-phpfpm.template"
  else
    export vhostfile="$templatesdir/vhostHttps-sellyoursaas.template"
    export vhostfilesuspended="$templatesdir/vhostHttps-sellyoursaas-suspended.template"
    export vhostfilemaintenance="$templatesdir/vhostHttps-sellyoursaas-maintenance.template"
    export fpmpoolfiletemplate="$templatesdir/osuxxx.template"
  fi
elif [[ "x$phpfpm" != "x" ]]; then
  export vhostfile="$scriptdir/templates/vhostHttps-phpfpm-sellyoursaas.template"
	export vhostfilesuspended="$scriptdir/templates/vhostHttps-phpfpm-sellyoursaas-suspended.template"
	export vhostfilemaintenance="$scriptdir/templates/vhostHttps-phpfpm-sellyoursaas-maintenance.template"
	export fpmpoolfiletemplate="$scriptdir/templates/phppool-phpfpm.template"
	export fpmservicefiletemplate="$scriptdir/templates/poolservice-phpfpm.template"
else
	export vhostfile="$scriptdir/templates/vhostHttps-sellyoursaas.template"
	export vhostfilesuspended="$scriptdir/templates/vhostHttps-sellyoursaas-suspended.template"
	export vhostfilemaintenance="$scriptdir/templates/vhostHttps-sellyoursaas-maintenance.template"
	export fpmpoolfiletemplate="$scriptdir/templates/osuxxx.template"
fi



if [ "$(id -u)" != "0" ]; then
	echo "This script must be run as root" 1>&2
	exit 100
fi

if [ "x$1" == "x" ]; then
	echo "Missing parameter 1 - mode (deploy|deployall|undeploy|undeployall)" 1>&2
	exit 1
fi
if [ "x$2" == "x" ]; then
	echo "Missing parameter 2 - osusername" 1>&2
	exit 2
fi
if [ "x$3" == "x" ]; then
	echo "Missing parameter 3 - ospassword" 1>&2
	exit 3
fi
if [ "x$4" == "x" ]; then
	echo "Missing parameter 4 - instancename" 1>&2
	exit 4
fi
if [ "x$5" == "x" ]; then
	echo "Missing parameter 5 - domainname" 1>&2
	exit 5
fi
if [ "x$6" == "x" ]; then
	echo "Missing parameter 6 - dbname" 1>&2
	exit 6
fi
if [ "x$7" == "x" ]; then
	echo "Missing parameter 7 - dbport" 1>&2
	exit 7
fi
if [ "x$8" == "x" ]; then
	echo "Missing parameter 8 - dbusername" 1>&2
	exit 8
fi
if [ "x$9" == "x" ]; then
	echo "Missing parameter 9 - dbpassword" 1>&2
	exit 9
fi
if [ "x${22}" == "x" ]; then
	echo "Missing parameter 22 - EMAILFROM" 1>&2
	exit 22
fi
if [ "x${23}" == "x" ]; then
	echo "Missing parameter 23 - REMOTEIP" 1>&2
	exit 23
fi


export mode=$1
export osusername=$2
export ospassword=$3
export instancename=$4
export domainname=$5

export dbname=$6
export dbport=$7
export dbusername=$8
export dbpassword=$9

export fileforconfig1=${10//£/ }
export targetfileforconfig1=${11//£/ }
export dirwithdumpfile=${12//£/ }
export dirwithsources1=${13}
export targetdirwithsources1=${14}
export dirwithsources2=${15}
export targetdirwithsources2=${16}
export dirwithsources3=${17}
export targetdirwithsources3=${18}
export cronfile=${19}
export cliafter=${20}
export targetdir=${21}
export EMAILTO=${22}
export REMOTEIP=${23}
export SELLYOURSAAS_ACCOUNT_URL=${24}
export instancenameold=${25}
export domainnameold=${26}
export customurl=${27//£/ }
if [ "x$customurl" == "x-" ]; then
	customurl=""
fi
export contractlineid=${28}
export EMAILFROM=${29}
# CERTIFFORCUSTOMDOMAIN. Example: withY.mysaasdomain.com, myowndomain.com
export CERTIFFORCUSTOMDOMAIN=${30}
if [ "x$CERTIFFORCUSTOMDOMAIN" == "x-" ]; then
	CERTIFFORCUSTOMDOMAIN=""
fi
export archivedir=${31}
export SSLON=${32}
export apachereload=${33}
export ALLOWOVERRIDE=${34//£/ }
if [ "x$ALLOWOVERRIDE" == "x-" ]; then
	ALLOWOVERRIDE=""
fi
export VIRTUALHOSTHEAD=${35//£/ }
if [ "x$VIRTUALHOSTHEAD" == "x-" ]; then
	VIRTUALHOSTHEAD=""
fi
# Escape chars that have a special meaning in the replacement of a sed 's;;;' command, to avoid sed injection
export VIRTUALHOSTHEADFORSED=$(printf '%s' "$VIRTUALHOSTHEAD" | tr -d '\r\n' | sed -e 's/[\\;&]/\\&/g')
export ispaidinstance=${36}
export SELLYOURSAAS_LOGIN_FOR_SUPPORT=${37}
export directaccess=${38}
export sshaccesstype=${39}
export INCLUDEFROMCONTRACT=${40//£/ }
if [ "x$INCLUDEFROMCONTRACT" == "x-" ]; then
	INCLUDEFROMCONTRACT=""
fi

export CUSTOMDOMAIN=${46}
export cliafterdeployoption=${49}



export ErrorLog='#ErrorLog'

export instancedir=$targetdir/$osusername/$dbname
export fqn=$instancename.$domainname
export fqnold=$instancenameold.$domainnameold
export CRONHEAD=${VIRTUALHOSTHEAD/php_value date.timezone /TZ=}

# possibility to change the ssl certificates name
export webSSLCertificateCRT=`grep '^websslcertificatecrt=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$webSSLCertificateCRT" == "x" ]]; then
	export webSSLCertificateCRT=with.sellyoursaas.com.crt
fi
export webSSLCertificateKEY=`grep '^websslcertificatekey=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$webSSLCertificateKEY" == "x" ]]; then
	export webSSLCertificateKEY=with.sellyoursaas.com.key
fi
export webSSLCertificateIntermediate=`grep '^websslcertificateintermediate=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$webSSLCertificateIntermediate" == "x" ]]; then
	export webSSLCertificateIntermediate=with.sellyoursaas.com-intermediate.crt
fi

export usecompressformatforarchive=`grep '^usecompressformatforarchive=' /etc/sellyoursaas.conf | cut -d '=' -f 2`

# possibility to change the path of sellyoursass directory
olddoldataroot="/home/admin/wwwroot/dolibarr_documents"
newdoldataroot=`grep '^doldataroot=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$newdoldataroot" != "x" ]]; then
	fileforconfig1=${fileforconfig1/$olddoldataroot/$newdoldataroot}
	dirwithdumpfile=${dirwithdumpfile/$olddoldataroot/$newdoldataroot}
	dirwithsources1=${dirwithsources1/$olddoldataroot/$newdoldataroot}
	dirwithsources2=${dirwithsources2/$olddoldataroot/$newdoldataroot}
	dirwithsources3=${dirwithsources3/$olddoldataroot/$newdoldataroot}
	cronfile=${cronfile/$olddoldataroot/$newdoldataroot}
	cliafter=${cliafter/$olddoldataroot/$newdoldataroot}
	cliafterdeployoption=${cliafterdeployoption/$olddoldataroot/$newdoldataroot}
fi

# For debug
echo `date +'%Y-%m-%d %H:%M:%S'`" input params for $0:"
echo "mode = $mode"
echo "osusername = $osusername"
echo "ospassword = XXXXXX"
echo "instancename = $instancename"
echo "domainname = $domainname"
echo "dbname = $dbname"
echo "dbport = $dbport"
echo "dbusername = $dbusername"
echo "dbpassword = XXXXXX"
echo "fileforconfig1 = $fileforconfig1"
echo "targetfileforconfig1 = $targetfileforconfig1"
echo "dirwithdumpfile = $dirwithdumpfile"
echo "dirwithsources1 = $dirwithsources1"
echo "targetdirwithsources1 = $targetdirwithsources1"
echo "dirwithsources2 = $dirwithsources2"
echo "targetdirwithsources2 = $targetdirwithsources2"
echo "dirwithsources3 = $dirwithsources3"
echo "targetdirwithsources3 = $targetdirwithsources3"
echo "cronfile = $cronfile"
echo "cliafter = $cliafter"
echo "targetdir = $targetdir"
echo "EMAILTO = $EMAILTO"
echo "REMOTEIP = $REMOTEIP"
echo "SELLYOURSAAS_ACCOUNT_URL = $SELLYOURSAAS_ACCOUNT_URL"
echo "instancenameold = $instancenameold"
echo "domainnameold = $domainnameold"
echo "customurl = $customurl"
echo "contractlineid = $contractlineid"
echo "EMAILFROM = $EMAILFROM"
echo "CERTIFFORCUSTOMDOMAIN = $CERTIFFORCUSTOMDOMAIN"
echo "archivedir = $archivedir"
echo "SSLON = $SSLON"
echo "apachereload = $apachereload"
# ALLOWOVERRIDE come from package
echo "ALLOWOVERRIDE = $ALLOWOVERRIDE"
# VIRTUALHOSTHEAD come from contract
echo "VIRTUALHOSTHEAD = $VIRTUALHOSTHEAD"
echo "ispaidinstance = $ispaidinstance"
echo "SELLYOURSAAS_LOGIN_FOR_SUPPORT = $SELLYOURSAAS_LOGIN_FOR_SUPPORT"
echo "directaccess = $directaccess"
echo "sshaccesstype = $sshaccesstype"
echo "ErrorLog = $ErrorLog"

echo `date +'%Y-%m-%d %H:%M:%S'`" calculated params:"
echo "templatesdir (from /etc/sellyoursaas.conf) = $templatesdir"
echo "instancedir (from /etc/sellyoursaas.conf) = $instancedir"
echo "webSSLCertificateCRT = $webSSLCertificateCRT"
echo "webSSLCertificateKEY = $webSSLCertificateKEY"
echo "webSSLCertificateIntermediate = $webSSLCertificateIntermediate"
echo "vhostfile = $vhostfile"
echo "fqn = $fqn"
echo "fqnold = $fqnold"
echo "CRONHEAD = $CRONHEAD"


MYSQL=`which mysql`
MYSQLDUMP=`which mysqldump`

echo "Search database server name and port for deployment server in /etc/sellyoursaas.conf"
dbserverhost=`grep '^databasehostdeployment=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$dbserverhost" == "x" ]]; then
	dbserverhost="localhost"
fi
dbserverport=`grep '^databaseportdeployment=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$dbserverport" == "x" ]]; then
	dbserverport="3306"
fi

echo "Search admin database credential for deployment server in /etc/sellyoursaas.conf"
dbadminuser=`grep '^databaseuserdeployment=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$dbadminuser" == "x" ]]; then
	dbadminuser="sellyoursaas"
fi
dbadminpass=`grep '^databasepassdeployment=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$dbadminpass" == "x" ]]; then
	dbadminpass=`grep '^databasepass=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
	if [[ "x$dbadminpass" == "x" ]]; then
		echo Failed to get password for mysql admin user
		exit 10
	fi
fi
dbforcesetpassword=`grep '^dbforcesetpassword=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$dbforcesetpassword" == "x" ]]; then
	dbforcesetpassword="0"
fi
dnsserver=`grep '^dnsserver=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$dnsserver" == "x" ]]; then
	echo Failed to get dns server parameters
	exit 11
fi

if [[ ! -d $archivedir ]]; then
	echo Failed to find archive directory $archivedir
	echo "Failed to $mode instance $instancename.$domainname with: Failed to find archive directory $archivedir" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deploy/undeploy" $EMAILTO
	exit 12
fi

archivetestinstances=`grep '^archivetestinstances=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
archivepaidinstances=1

testorconfirm="confirm"



# Create user and directory

deploy_prepare_user_and_dirs

deploy_remove_logs_and_jail



# Create/Remove DNS entry

if [[ "$dnsserver" == "1" ]]; then

	if [[ "$mode" == "deploy" || "$mode" == "deployall" ]]; then

		export ZONE="$domainname.hosts"

		#$ttl 1d
		#$ORIGIN with.dolicloud.com.
		#@               IN     SOA   ns1with.dolicloud.com. admin.dolicloud.com. (
		#                2017051526       ; serial
		#                600              ; refresh = 10 minutes
		#                300              ; update retry = 5 minutes
		#                604800           ; expiry = 3 weeks + 12 hours
		#                660              ; negative ttl
		#                )
		#                NS              ns1with.dolicloud.com.
		#                NS              ns2with.dolicloud.com.
		#                IN      TXT     "v=spf1 mx ~all".
		#
		#@               IN      A       79.137.96.15
		#
		#
		#$ORIGIN with.dolicloud.com.
		#
		#; other sub-domain records

		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Add DNS entry for $instancename in $domainname - Test with cat /etc/bind/${ZONE} | grep '^$instancename ' 2>&1"

		cat /etc/bind/${ZONE} | grep "^$instancename " 2>&1
		notfound=$?
		echo notfound=$notfound

		if [[ $notfound == 0 ]]; then
			echo "entry $instancename already found into host /etc/bind/${ZONE}"
		else
			echo "cat /etc/bind/${ZONE} | grep -v '^$instancename ' > /tmp/${ZONE}.$PID"
			cat /etc/bind/${ZONE} | grep -v "^$instancename " > /tmp/${ZONE}.$PID

			echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Add $instancename A $REMOTEIP into tmp host file"
			echo $instancename A $REMOTEIP >> /tmp/${ZONE}.$PID

			# we're looking line containing this comment
			export DATE=`date +%y%m%d%H`
			export NEEDLE="serial"
			curr=$(/bin/grep -e "${NEEDLE}$" /tmp/${ZONE}.$PID | /bin/sed -n "s/^\s*\([0-9]*\)\s*;\s*${NEEDLE}\s*/\1/p")
			# replace if current date is shorter (possibly using different format)
			echo "/bin/grep -e \"${NEEDLE}$\" /tmp/${ZONE}.$PID | /bin/sed -n \"s/^\s*\([0-9]*\)\s*;\s*${NEEDLE}\s*/\1/p\""
			echo "Current bind counter during $mode is $curr"
			if [ "x$curr" == "x" ]; then
				echo Error when editing the DNS file during a deployment. Failed to find bind counter in file /tmp/${ZONE}.$PID. Sending email to $EMAILTO
				echo "Failed to deployall instance $instancename.$domainname with: Error when editing the DNS file. Failed to find bind counter in file /tmp/${ZONE}.$PID" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
				exit 15
			fi
			if [ ${#curr} -lt ${#DATE} ]; then
			  serial="${DATE}00"
			else
			  prefix=${curr::-2}
			  if [ "$DATE" -eq "$prefix" ]; then # same day
			    num=${curr: -2} # last two digits from serial number
			    num=$((10#$num + 1)) # force decimal representation, increment
			    serial="${DATE}$(printf '%02d' $num )" # format for 2 digits
			  else
			    serial="${DATE}00" # just update date
			  fi
			fi
			echo Replace serial in /tmp/${ZONE}.$PID with ${serial}
			/bin/sed -i -e "s/^\(\s*\)[0-9]\{0,\}\(\s*;\s*${NEEDLE}\)$/\1${serial}\2/" /tmp/${ZONE}.$PID

			echo `date +'%Y-%m-%d %H:%M:%S'`" Test temporary file with named-checkzone $domainname /tmp/${ZONE}.$PID"

			named-checkzone $domainname /tmp/${ZONE}.$PID
			if [[ "$?x" != "0x" ]]; then
				echo Error when editing the DNS file during a deployment. File /tmp/${ZONE}.$PID is not valid. Sending email to $EMAILFROM
				echo "Failed to deployall instance $instancename.$domainname with: Error when editing the DNS file. File /tmp/${ZONE}.$PID is not valid" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
				exit 16
			fi

			echo `date +'%Y-%m-%d %H:%M:%S'`" **** Archive file with cp /etc/bind/${ZONE} /etc/bind/archives/${ZONE}-$nowfile"
			cp /etc/bind/${ZONE} /etc/bind/archives/${ZONE}-$nowfile

			echo `date +'%Y-%m-%d %H:%M:%S'`" **** Move new host file"
			mv -fu /tmp/${ZONE}.$PID /etc/bind/${ZONE}

			echo `date +'%Y-%m-%d %H:%M:%S'`" **** Restore ownership and permission of zone file, lost by the mv (mv keeps umask permission of the tmp file)"
			chown root:bind /etc/bind/${ZONE}
			chmod 644 /etc/bind/${ZONE}

			echo `date +'%Y-%m-%d %H:%M:%S'`" **** Reload dns with rndc reload $domainname"
			rndc reload $domainname
			#/etc/init.d/bind9 reload

			echo `date +'%Y-%m-%d %H:%M:%S'`" **** nslookup $fqn 127.0.0.1"
			nslookup $fqn 127.0.0.1
			if [[ "$?x" != "0x" ]]; then
				echo Error after reloading DNS. nslookup of $fqn fails on first try. We wait a little bit to make another try.
				sleep 3
				nslookup $fqn 127.0.0.1
				if [[ "$?x" != "0x" ]]; then
					echo Error after reloading DNS. nslookup of $fqn fails on second try too.
					echo "Failed to deployall instance $instancename.$domainname with: Error after reloading DNS. nslookup of $fqn fails of 2 tries." | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
					exit 17
				fi
			fi
		fi
	fi

	if [[ "$mode" == "undeploy" || "$mode" == "undeployall" ]]; then

		export ZONE="$domainname.hosts"

		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Remove DNS entry for $instancename in $domainname - Test with cat /etc/bind/${ZONE} | grep '^$instancename '"

		cat /etc/bind/${ZONE} | grep "^$instancename " 2>&1
		notfound=$?
		echo notfound=$notfound

		if [[ $notfound == 1 ]]; then
			echo `date +'%Y-%m-%d %H:%M:%S'`" entry $instancename already not found into host /etc/bind/${ZONE}"
		else
			echo "cat /etc/bind/${ZONE} | grep -v '^$instancename ' > /tmp/${ZONE}.$PID"
			cat /etc/bind/${ZONE} | grep -v "^$instancename " > /tmp/${ZONE}.$PID

			#echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Add $instancename A $REMOTEIP into tmp host file"
			#echo $instancename A $REMOTEIP >> /tmp/${ZONE}.$PID

			# we're looking line containing this comment
			export DATE=`date +%y%m%d%H`
			export NEEDLE="serial"
			curr=$(/bin/grep -e "${NEEDLE}$" /tmp/${ZONE}.$PID | /bin/sed -n "s/^\s*\([0-9]*\)\s*;\s*${NEEDLE}\s*/\1/p")
			# replace if current date is shorter (possibly using different format)
			echo "/bin/grep -e \"${NEEDLE}$\" /tmp/${ZONE}.$PID | /bin/sed -n \"s/^\s*\([0-9]*\)\s*;\s*${NEEDLE}\s*/\1/p\""
			echo "Current bind counter during $mode is $curr"
			if [ ${#curr} -lt ${#DATE} ]; then
			  serial="${DATE}00"
			else
			  prefix=${curr::-2}
			  if [ "$DATE" -eq "$prefix" ]; then # same day
			    num=${curr: -2} # last two digits from serial number
			    num=$((10#$num + 1)) # force decimal representation, increment
			    serial="${DATE}$(printf '%02d' $num )" # format for 2 digits
			  else
			    serial="${DATE}00" # just update date
			  fi
			fi
			echo Replace serial in /tmp/${ZONE}.$PID with ${serial}
			/bin/sed -i -e "s/^\(\s*\)[0-9]\{0,\}\(\s*;\s*${NEEDLE}\)$/\1${serial}\2/" /tmp/${ZONE}.$PID

			echo `date +'%Y-%m-%d %H:%M:%S'`" Test temporary file with named-checkzone $domainname /tmp/${ZONE}.$PID"

			named-checkzone $domainname /tmp/${ZONE}.$PID
			if [[ "$?x" != "0x" ]]; then
				echo Error when editing the DNS file un undeployment. File /tmp/${ZONE}.$PID is not valid
				echo "Failed to deployall instance $instancename.$domainname with: Error when editing the DNS file. File /tmp/${ZONE}.$PID is not valid" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
				exit 18
			fi

			echo `date +'%Y-%m-%d %H:%M:%S'`" **** Archive file with cp /etc/bind/${ZONE} /etc/bind/archives/${ZONE}-$nowfile"
			cp /etc/bind/${ZONE} /etc/bind/archives/${ZONE}-$nowfile

			echo `date +'%Y-%m-%d %H:%M:%S'`" **** Move new host file with mv -fu /tmp/${ZONE}.$PID /etc/bind/${ZONE}"
			mv -fu /tmp/${ZONE}.$PID /etc/bind/${ZONE}

			echo `date +'%Y-%m-%d %H:%M:%S'`" **** Restore ownership and permission of zone file, lost by the mv (mv keeps umask permission of the tmp file)"
			chown root:bind /etc/bind/${ZONE}
			chmod 644 /etc/bind/${ZONE}

			echo `date +'%Y-%m-%d %H:%M:%S'`" **** Reload dns with rndc reload $domainname"
			rndc reload $domainname
			#/etc/init.d/bind9 reload

			#echo `date +'%Y-%m-%d %H:%M:%S'`" **** nslookup $fqn 127.0.0.1"
			#nslookup $fqn 127.0.0.1
			#if [[ "$?x" != "0x" ]]; then
			#	echo Error after reloading DNS. nslookup of $fqn fails.
			#	echo "Failed to deployall instance $instancename.$domainname with: Error after reloading DNS. nslookup of $fqn fails. " | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
			#	exit 1
			#fi
		fi

	fi

fi


# Deploy files

deploy_instance_files

# Undeploy option files
undeploy_option_files

# Undeploy config file

undeploy_instance_config


# Undeploy/Archive files

if [[ "$mode" == "undeploy" || "$mode" == "undeployall" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Undeploy files that are into $targetdir/$osusername/$dbname ispaidinstance = $ispaidinstance archivedir = $archivedir"

	# If the dir where instance was deployed still exists, we move it manually
	if [ -d $targetdir/$osusername/$dbname ]; then
		echo The dir $targetdir/$osusername/$dbname still exists, we archive it
		if [ -d $archivedir/$osusername/$dbname ]; then				# Should not happen
			echo The target archive directory $archivedir/$osusername/$dbname already exists, so we overwrite files into existing archive
			echo cp -pr $targetdir/$osusername/$dbname $archivedir/$osusername
			cp -pr $targetdir/$osusername/$dbname $archivedir/$osusername

			if [[ $testorconfirm == "confirm" ]]
			then
				rm -fr $targetdir/$osusername/$dbname
			fi
		else														# This is the common case of archiving after an undeploy
			echo `date +'%Y-%m-%d %H:%M:%S'`
			if [[ $testorconfirm == "confirm" ]]
			then
				mkdir $archivedir/$osusername
				mkdir $archivedir/$osusername/$dbname


				if [[ "x$ispaidinstance" == "x1" ]]; then
					if [[ "x$archivepaidinstances" == "x0" ]]; then
						if [[ -x /usr/bin/zstd && "x$usecompressformatforarchive" == "xzstd" ]]; then
							echo "Archive of test instances are disabled. We discard the tar c -I zstd --exclude-vcs -f $archivedir/$osusername/$osusername.tar.zst $targetdir/$osusername/$dbname"
						else
							echo "Archive of test instances are disabled. We discard the tar cz --exclude-vcs -f $archivedir/$osusername/$osusername.tar.gz $targetdir/$osusername/$dbname"
						fi
					else
						if [[ -x /usr/bin/zstd && "x$usecompressformatforarchive" == "xzstd" ]]; then
							echo tar c -I zstd --exclude-vcs -f $archivedir/$osusername/$osusername.tar.zst $targetdir/$osusername/$dbname
							tar c -I zstd --exclude-vcs -f $archivedir/$osusername/$osusername.tar.zst $targetdir/$osusername/$dbname
						else
							echo tar cz --exclude-vcs -f $archivedir/$osusername/$osusername.tar.gz $targetdir/$osusername/$dbname
							tar cz --exclude-vcs -f $archivedir/$osusername/$osusername.tar.gz $targetdir/$osusername/$dbname
						fi
					fi
				else
					if [[ "x$archivetestinstances" == "x0" ]]; then
						if [[ -x /usr/bin/zstd && "x$usecompressformatforarchive" == "xzstd" ]]; then
							echo "Archive of test instances are disabled. We discard the tar c -I zstd --exclude-vcs -f $archivedir/$osusername/$osusername.tar.zst $targetdir/$osusername/$dbname"
						else
							echo "Archive of test instances are disabled. We discard the tar cz --exclude-vcs -f $archivedir/$osusername/$osusername.tar.gz $targetdir/$osusername/$dbname"
						fi
					else
						if [[ -x /usr/bin/zstd && "x$usecompressformatforarchive" == "xzstd" ]]; then
							echo tar c -I zstd --exclude-vcs -f $archivedir/$osusername/$osusername.tar.zst $targetdir/$osusername/$dbname
							tar c -I zstd --exclude-vcs -f $archivedir/$osusername/$osusername.tar.zst $targetdir/$osusername/$dbname
						else
							echo tar cz --exclude-vcs -f $archivedir/$osusername/$osusername.tar.gz $targetdir/$osusername/$dbname
							tar cz --exclude-vcs -f $archivedir/$osusername/$osusername.tar.gz $targetdir/$osusername/$dbname
						fi
					fi
				fi

				echo `date +'%Y-%m-%d %H:%M:%S'`
				echo rm -fr $targetdir/$osusername/$dbname
				rm -fr $targetdir/$osusername/$dbname
				echo `date +'%Y-%m-%d %H:%M:%S'`
				echo chown -R root $archivedir/$osusername
				chown -R root $archivedir/$osusername
				echo chmod -R o-rwx $archivedir/$osusername
				chmod -R o-rwx $archivedir/$osusername
			fi
		fi
	else
		echo The dir $targetdir/$osusername/$dbname seems already removed/archived
	fi

	# Note, we have archived the dir for instance but the dir for user and the user is still here. Will be removed by clean.sh or at end if mode = undeployall
fi


# Deploy config file

deploy_instance_config



# Create/Disable Apache virtual host

deploy_web_vhost

undeploy_web_vhost



# Install/Uninstall cron

if [[ "$mode" == "deploy" || "$mode" == "deployall" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Install cron file $cronfile"

	if [[ -s $cronfile ]]
	then
		if [[ -f /var/spool/cron/crontabs/$osusername ]]; then
			echo merge existing $cronfile with existing /var/spool/cron/crontabs/$osusername
			# We remove the line that contains the dbname, TZ and comment into the tmp file
			echo "cat /var/spool/cron/crontabs/$osusername | grep -v $dbname | grep -v 'TZ=' | grep -v '^#' > /tmp/$dbname.tmp"
			cat /var/spool/cron/crontabs/$osusername | grep -v "$dbname" | grep -v "TZ=" | grep -v "^#" > /tmp/$dbname.tmp
			# Now we add the lines to use for this instance into the tmp file
			echo "cat $cronfile >> /tmp/$dbname.tmp"
			cat $cronfile >> /tmp/$dbname.tmp
			# Then we add an empty line (otherwise the last line is ignored)
			#echo "echo >> /tmp/$dbname.tmp"
			#echo >> /tmp/$dbname.tmp
			echo cp /tmp/$dbname.tmp /var/spool/cron/crontabs/$osusername
			cp /tmp/$dbname.tmp /var/spool/cron/crontabs/$osusername
			echo rm -f /tmp/$dbname.tmp
			rm -f /tmp/$dbname.tmp
		else
			echo cron file /var/spool/cron/crontabs/$osusername does not exists yet
			echo cp $cronfile /var/spool/cron/crontabs/$osusername
			cp $cronfile /var/spool/cron/crontabs/$osusername
		fi

		chown $osusername:$osusername /var/spool/cron/crontabs/$osusername
		chmod 600 /var/spool/cron/crontabs/$osusername
	else
		echo There is no cron file to install
	fi
fi

if [[ "$mode" == "undeploy" || "$mode" == "undeployall" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Remove cron file /var/spool/cron/crontabs/$osusername"
	if [ -s /var/spool/cron/crontabs/$osusername ]; then
		mkdir -p /var/spool/cron/crontabs.disabled
		rm -f /var/spool/cron/crontabs.disabled/$osusername
		echo cp /var/spool/cron/crontabs/$osusername /var/spool/cron/crontabs.disabled/$osusername
		cp /var/spool/cron/crontabs/$osusername /var/spool/cron/crontabs.disabled/$osusername

		# Remove the cron file
		echo rm -f /var/spool/cron/crontabs/$osusername
		rm -f /var/spool/cron/crontabs/$osusername
	else
		echo cron file /var/spool/cron/crontabs/$osusername already removed or empty
	fi
fi
if [[ "$mode" == "undeployall" ]]; then

	echo rm -f /var/spool/cron/crontabs.disabled/$osusername
	rm -f /var/spool/cron/crontabs.disabled/$osusername

fi


# Create database (last step, the longer one)

if [[ "$mode" == "deploy" || "$mode" == "deployall" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create database $dbname for user $dbusername"

	Q1="CREATE DATABASE IF NOT EXISTS $dbname; "
	#Q2="CREATE USER IF NOT EXISTS '$dbusername'@'localhost' IDENTIFIED BY '$dbpassword'; "
	Q2="CREATE USER '$dbusername'@'localhost' IDENTIFIED BY '$dbpassword'; "
	SQL="${Q1}${Q2}"
	echo "$MYSQL -A -h $dbserverhost -P $dbserverport -u$dbadminuser -pXXXXXX -e \"$SQL\""
	$MYSQL -A -h $dbserverhost -P $dbserverport -u$dbadminuser -p$dbadminpass -e "$SQL"

	Q1="CREATE DATABASE IF NOT EXISTS $dbname; "
	#Q2="CREATE USER IF NOT EXISTS '$dbusername'@'%' IDENTIFIED BY '$dbpassword'; "
	Q2="CREATE USER '$dbusername'@'%' IDENTIFIED BY '$dbpassword'; "
	SQL="${Q1}${Q2}"
	echo "$MYSQL -A -h $dbserverhost -P $dbserverport -u$dbadminuser -pXXXXXX -e \"$SQL\""
	$MYSQL -A -h $dbserverhost -P $dbserverport -u$dbadminuser -p$dbadminpass -e "$SQL"

	# For mariadb by default
	Q1="GRANT CREATE,CREATE TEMPORARY TABLES,CREATE VIEW,DROP,DELETE,INSERT,SELECT,UPDATE,ALTER,INDEX,LOCK TABLES,REFERENCES,SHOW VIEW ON $dbname.* TO '$dbusername'@'localhost'; "
	Q2="GRANT CREATE,CREATE TEMPORARY TABLES,CREATE VIEW,DROP,DELETE,INSERT,SELECT,UPDATE,ALTER,INDEX,LOCK TABLES,REFERENCES,SHOW VIEW ON $dbname.* TO '$dbusername'@'%'; "
	Q2a=""
	Q2b=""

	# Replaced with SET PASSWORD done later. Obsolete since MariaDB 10.4
	#Q3="UPDATE mysql.user SET Password=PASSWORD('$dbpassword') WHERE User='$dbusername'; "
	#Q3a=""
	#Q3b=""

	# If we use mysql and not mariadb, we set password differently
	dpkg -l | grep mariadb > /dev/null
	if [[ $? == "1" || $dbforcesetpassword == "1" ]]; then
		# For mysql 8.0.32+
		Q2a="GRANT FLUSH_TABLES ON *.* TO '$dbusername'@'localhost'; "
		Q2b="GRANT FLUSH_TABLES ON *.* TO '$dbusername'@'%'; "

		# For all mysql
		#Q3="SET PASSWORD FOR '$dbusername' = PASSWORD('$dbpassword'); "
		#Q3a="SET PASSWORD FOR '$dbusername'@'localhost' = PASSWORD('$dbpassword'); "
		#Q3b="SET PASSWORD FOR '$dbusername'@'%' = PASSWORD('$dbpassword'); "
	fi

	# For all mysql and mariadb
	Q3="SET PASSWORD FOR '$dbusername' = PASSWORD('$dbpassword'); "
	Q3a="SET PASSWORD FOR '$dbusername'@'localhost' = PASSWORD('$dbpassword'); "
	Q3b="SET PASSWORD FOR '$dbusername'@'%' = PASSWORD('$dbpassword'); "

	Q4="FLUSH PRIVILEGES; "
	SQL="${Q1}${Q2}${Q2a}${Q2b}${Q3}${Q3a}${Q3b}${Q4}"
	echo "$MYSQL -A -h $dbserverhost -P $dbserverport -u$dbadminuser -pXXXXXX -e \"$SQL\""
	$MYSQL -A -h $dbserverhost -P $dbserverport -u$dbadminuser -p$dbadminpass -e "$SQL"

	echo "You can test with mysql $dbname -h $dbserverhost -P $dbserverport -u $dbusername -pXXXXXX"

	# Load dump file
	echo `date +'%Y-%m-%d %H:%M:%S'`" Search dumpfile into $dirwithdumpfile"
	if [[ -s $dirwithdumpfile/.sellyoursaas.deploy.meta ]]; then
		listoffiles=`cat $dirwithdumpfile/.sellyoursaas.deploy.meta 2>/dev/null`
		echo `date +'%Y-%m-%d %H:%M:%S'`" list of sql files found into .sellyoursaas.deploy.meta: $listoffiles"
	else
		listoffiles=`ls -A -t $dirwithdumpfile/*.sql 2>/dev/null`
		echo `date +'%Y-%m-%d %H:%M:%S'`" list of sql files found by a ls: $listoffiles"
	fi

	for dumpfile in $listoffiles
	do
		echo "$MYSQL -A -h $dbserverhost -P $dbserverport -u$dbadminuser -pXXXXXX -D $dbname < $dumpfile"
		$MYSQL -A -h $dbserverhost -P $dbserverport -u$dbadminuser -p$dbadminpass -D $dbname < $dumpfile
		result=$?
		if [[ "x$result" != "x0" ]]; then
			echo Failed to load dump file $dumpfile
			echo "Failed to $mode instance $instancename.$domainname with: Failed to load dump file $dumpfile" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deploy/undeploy" $EMAILTO
			exit 25
		fi
	done

fi


# Drop database

if [[ "$mode" == "undeploy" || "$mode" == "undeployall" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Archive and dump database $dbname in $archivedir/$osusername"

	echo "Do a dump of database $dbname - may fails if already removed"
	mkdir -p $archivedir/$osusername
	if [[ -x /usr/bin/zstd && "x$usecompressformatforarchive" == "xzstd" ]]; then
		echo "$MYSQLDUMP --no-tablespaces -h $dbserverhost -P $dbserverport -u$dbadminuser -pXXXXXX $dbname | zstd -z -9 -q > $archivedir/$osusername/dump.$dbname.$nowfile.sql.zst"
		$MYSQLDUMP --no-tablespaces -h $dbserverhost -P $dbserverport -u$dbadminuser -p$dbadminpass $dbname | zstd -z -9 -q > "$archivedir/$osusername/dump.$dbname.$nowfile.sql.zst"
	else
		echo "$MYSQLDUMP --no-tablespaces -h $dbserverhost -P $dbserverport -u$dbadminuser -pXXXXXX $dbname | gzip > $archivedir/$osusername/dump.$dbname.$nowfile.sql.gz"
		$MYSQLDUMP --no-tablespaces -h $dbserverhost -P $dbserverport -u$dbadminuser -p$dbadminpass $dbname | gzip > "$archivedir/$osusername/dump.$dbname.$nowfile.sql.gz"
	fi

	if [[ "x$?" == "x0" ]]; then
		echo "Now drop the database and user"
		echo "echo \"DROP DATABASE $dbname;\" | $MYSQL -h $dbserverhost -P $dbserverport -u$dbadminuser -pXXXXXX $dbname"
		echo "echo \"DROP USER '$dbusername'@'%';\" | $MYSQL -h $dbserverhost -P $dbserverport -u$dbadminuser -pXXXXXX"
		echo "echo \"DROP USER '$dbusername'@'localhost';\" | $MYSQL -h $dbserverhost -P $dbserverport -u$dbadminuser -pXXXXXX"
		if [[ $testorconfirm == "confirm" ]]; then
			echo "DROP DATABASE $dbname;" | $MYSQL -h $dbserverhost -P $dbserverport -u$dbadminuser -p$dbadminpass $dbname
			echo "DROP USER '$dbusername'@'%';" | $MYSQL -h $dbserverhost -P $dbserverport -u$dbadminuser -p$dbadminpass
			echo "DROP USER '$dbusername'@'localhost';" | $MYSQL -h $dbserverhost -P $dbserverport -u$dbadminuser -p$dbadminpass
		fi
	else
		echo "ERROR in dumping database, so we don't try to drop it"
	fi
fi


# Delete os directory and user + group

undeploy_remove_os_user


# Execute after CLI

if [[ "$mode" == "deploy" || "$mode" == "deployall" || "$mode" == "deployoption" ]]; then
	if [[ "x$cliafter" != "x" ]]; then
		if [ -f $cliafter ]; then
			echo `date +'%Y-%m-%d %H:%M:%S'`" Execute script with . $cliafter"
			. $cliafter
			if [[ "x$?" != "x0" ]]; then
				echo Error when running the CLI script $cliafter
				echo "Error when running the CLI script $cliafter" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
				exit 26
			fi
		fi
	fi
fi

# Execute after deploy option

if [[ "$mode" == "deployoption" ]]; then
	if [[ "x$cliafterdeployoption" != "x" ]]; then
		if [ -f $cliafterdeployoption ]; then
			echo `date +'%Y-%m-%d %H:%M:%S'`" Execute script with . $cliafterdeployoption"
			. $cliafterdeployoption
			if [[ "x$?" != "x0" ]]; then
				echo Error when running the CLI script $cliafterdeployoption
				echo "Error when running the CLI script $cliafterdeployoption" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
				exit 27
			fi
		fi
	fi
fi


if [[ "$mode" == "undeploy" ]]; then
	echo "$mode $instancename.$domainname" >> $targetdir/$osusername/$mode-$instancename.$domainname.txt
	echo "$mode $instancename.$domainname" >> $archivedir/$osusername/$mode-$instancename.$domainname.txt
fi
if [[ "$mode" == "undeployall" ]]; then
	echo "$mode $instancename.$domainname" >> $archivedir/$osusername/$mode-$instancename.$domainname.txt
fi


#if ! grep test_$i /etc/hosts >/dev/null; then
#	echo Add name test_$i into /etc/hosts
#	echo 127.0.0.1 test_$i >> /etc/hosts
#fi

echo `date +'%Y-%m-%d %H:%M:%S'`" Process of action $mode of $instancename.$domainname for user $osusername finished with no error"
echo `date +'%Y-%m-%d %H:%M:%S'`" return 0"
echo

exit 0
