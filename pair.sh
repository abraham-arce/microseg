#!/bin/bash
#
# Copyright 2013 Illumio, Inc. All Rights Reserved.
#

usage()
{
    cat << EOF
usage: $0 options

This script pairs a VEN with Illumio

OPTIONS:
   (-h | --help)                                 # Show help message
   (--management-server | -m) <hostname>         # MasterConfig Server hostname
   (--activation-code | -a) <code>               # Activation code
   (--name | -n) <name>                          # Server friendly name
   --proxy-server <proxy server URL>             # HTTP Proxy server URL
   --activation-file <file>                      # Stored activation info
   --env <label>                                 # Environment Label
   --loc <label>                                 # Location Label
   --role <label>                                # Role Label
   --app <label>                                 # Application Label
   --mode <illuminated | enforced | idle>        # Management mode
   --enforcement_mode <full | visibility_only | selective | idle>        # New Management mode
   --ephemeral <true | false>                    # Ephemeral workload
   --log-traffic <true | false>                  # Event Log traffic
   --visibility-level <flow_summary     |        # Set level of visibility
                       flow_drops       |
                       flow_off         |
                       enhanced_data_collection >
EOF
}

TAB=$'\t'
IS_MACOS=false

TMPV=$(uname -s)
STAT_SIZE="stat -c%s"
if [ "$TMPV" == "Darwin" ]; then
    IS_MACOS=true
    STAT_SIZE="/usr/bin/stat -f%z"
fi

exit_cleanup() {
    rm -f $0
    exit $1
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

get_sha256() {
  SUM="notfound"
  if command_exists sha256sum; then
    SUM=`sha256sum "$1" | awk {'print $1'}`
  elif command_exists gsha256sum; then
    SUM=`gsha256sum "$1" | awk {'print $1'}`
  elif command_exists openssl; then
    SUM=`openssl dgst -sha256 "$1" | awk -F'= ' {'print $2'}`
  elif command_exists shasum; then
    SUM=`shasum -a 256 "$1" | awk {'print $1'}`
  fi
  echo "$SUM"
}

function is_executable() {
    [ -x "$1" ] && return

    echo -e "\nERROR: Cannot execute script: '$1'"
    return 1
}

function is_ven_unpaired() {
    is_executable "$STATE_SCRIPT"
    test "$($STATE_SCRIPT)" == "unpaired"
}

function ensure_activatable_or_die() {
    if [[ -z $ACTCODE ]]
    then
         echo -e "\n$0: An activation code (--activation-code) is required"
         usage
         exit_cleanup 1
    fi

    if [[ -z $MASTERHOST ]]
    then
         echo -e \
           "\n$0: A master configuration server (--management-server) is required"
         usage
         exit_cleanup 1
    fi
}

function ensure_illumio_processes_shutdown() {
    if is_ven_unpaired; then return; fi

    echo -e "\nShutting Down Illumio Processes......."
    if ! is_executable "$AGENTCONTROL_SCRIPT"; then return $?; fi
    $AGENTCONTROL_SCRIPT stop > /dev/null 2>&1
}

function ensure_illumio_processes_started() {
    if is_ven_unpaired; then
        # If we're unpaired, then we must 'activate'. Ensure all our
        # environment variables are set properly before we try this.
        ensure_activatable_or_die
        if ! is_executable "$AGENTCONTROL_SCRIPT"; then return $?; fi
        $AGENTCONTROL_SCRIPT activate --management-server "$MASTERHOST" --activation-code "$ACTCODE"
        return
    fi

    # If we're paired, then just 'start'
    echo -e "\nStarting Illumio Processes......."
    $AGENTCONTROL_SCRIPT start > /dev/null 2>&1

    # Return the rc of this script. Do it explicitly to make it clearer
    . $AGENTSTATUS_SCRIPT
    return $?
}

# Must be not be sourced
if [[ $0 != */pair.sh ]] && [[ $0 != */prepare.sh ]]  && [[ $0 != */install.sh ]]
then
     echo
     echo "pair.sh: Script must not be sourced from calling shell"
     echo
     echo "Usage: pair.sh <args>"
     echo " OR    /bin/bash pair.sh <args>"
     echo
     exit_cleanup 1
fi

# Must be bash
if [ -z $EUID ]
then
     echo
     echo "$0: Script must be invoked using /bin/bash"
     echo
     echo "Usage: $0 <args>"
     echo " OR    /bin/bash $0 <args>"
     echo
     exit_cleanup 1
fi

# Must be superuser
if [ "$EUID" != "0" ]
then
     echo -e "\n$0: Must be superuser (root) to invoke script\n"
     exit_cleanup 1
fi

PATH=$PATH:/sbin:/usr/sbin
LOGFILE=/var/log/illumio_install.log
if [ -f $LOGFILE ]
then
    # Rotate if needed
    MAXFILESIZE=$((10*1024*1024))
    FILESIZE=$($STAT_SIZE "$LOGFILE")
    if [ $FILESIZE -gt $MAXFILESIZE ]
    then
      mv -f $LOGFILE $LOGFILE.old
    fi
fi

ACTCODE=
TESTMODE=
MASTERHOST=
PROXYSERVER=
SERVERNAME=
ENVLABEL=
ROLELABEL=
LOCLABEL=
APPLABEL=
MODETYPE=
EPHEMERAL=
LOGTRAFFIC=
VISIBILITY=
CURL_OPTIONS=

# Parse our options
while :
do
    if [ "$1" == "" ]
    then
        break
    fi

    case $1 in
        -h | --help | -\?)
            usage
            exit_cleanup 1
            ;;
        -t)
            TESTMODE=1
            shift
            ;;
        -m | --management-server)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            MASTERHOST=$2
            shift 2
            ;;
        -a | --activation-code)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            ACTCODE=$2
            shift 2
            ;;
        -n | --name)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            SERVERNAME=$2
            shift 2
            ;;
        --proxy-server)
            if [ "$2" == "" ]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit 1
            fi
            PROXYSERVER=$2
            if [ "$IS_MACOS" = true ]; then
                echo "--proxy-server option is ignored on macOS"
            else
                CURL_OPTIONS+="--proxy $PROXYSERVER "
            fi
            shift 2
            ;;
        --activation-file)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            if [ -f $2 ]
            then
                if [ -z $ACTCODE ]
                then
                    TMPV=`grep "^activation-code:" $2 | \
                        awk -F: '{print $2}' | sed "s/[ ${TAB}]//g"`
                    if [ ! -z $TMPV ]
                    then
                        ACTCODE=$TMPV
                    fi
                fi
                if [ -z $MASTERHOST ]
                then
                    TMPV=`grep "^management-server:" $2 | \
                        awk -F: '{print $2}' | sed "s/[ ${TAB}]//g"`
                    if [ ! -z $TMPV ]
                    then
                        MASTERHOST=$TMPV
                    fi
                fi
            fi
            shift 2
            ;;
        --role)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            ROLELABEL=$2
            shift 2
            ;;
        --loc)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            LOCLABEL=$2
            shift 2
            ;;
        --env)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            ENVLABEL=$2
            shift 2
            ;;
        --app)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            APPLABEL=$2
            shift 2
            ;;
        --mode)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            if [ "$2" == "illuminated" ] || \
               [ "$2" == "idle" ] || \
               [ "$2" == "enforced" ]
            then
                MODETYPE=$2
            else
                echo -e "\n$0: ERROR: Unknown mode: $2" >&2
                usage
                exit_cleanup 1
            fi
            shift 2
            ;;
        --enforcement_mode)
            if [ "$2" == "" ]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            if [ "$2" == "visibility_only" ]; then
               MODETYPE="illuminated"
            elif [ "$2" == "full" ]; then
               MODETYPE="enforced"
            elif [ "$2" == "selective" ]; then
               MODETYPE="selective"
            elif [ "$2" == "idle" ]; then
               MODETYPE="idle"
            else
                echo -e "\n$0: ERROR: Unknown mode: $2" >&2
                usage
                exit_cleanup 1
            fi
            shift 2
            ;;
        --ephemeral)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            if [ "$2" == "true" ] || \
               [ "$2" == "false" ]
            then
                EPHEMERAL=$2
            else
                echo -e "\n$0: ERROR: Unknown ephemeral value: $2" >&2
                usage
                exit_cleanup 1
            fi
            shift 2
            ;;
        --log-traffic)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            if [ "$2" == "true" ] || \
               [ "$2" == "false" ]
            then
                LOGTRAFFIC=$2
            else
                echo -e "\n$0: ERROR: Unknown log-traffic value: $2" >&2
                usage
                exit_cleanup 1
            fi
            shift 2
            ;;
        --visibility-level)
            if [ "$2" == "" ] || [[ $2 == -* ]]
            then
                echo -e "\n$0: ERROR: Invalid argument format" >&2
                usage
                exit_cleanup 1
            fi
            if [ "$2" == "enhanced_data_collection" ] || \
               [ "$2" == "flow_summary" ]     ||
               [ "$2" == "flow_drops" ]       ||
               [ "$2" == "flow_off" ]
            then
                VISIBILITY=$2
            else
                echo -e "\n$0: ERROR: Unknown visibility-level value: $2" >&2
                usage
                exit_cleanup 1
            fi
            shift 2
            ;;
        --insecure)
            CURL_OPTIONS+="--insecure "
            shift
            ;;
        -*)
            echo -e "\n$0: ERROR: Unknown option: $1" >&2
            usage
            exit_cleanup 1
            ;;
        *)
            echo -e "\n$0: ERROR: Unknown argument: $1" >&2
            usage
            exit_cleanup 1
            ;;
    esac
done

ensure_activatable_or_die

echo `date +%Y-%m-%dT%T%:z`" =============================" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`" Installing Illumio .........." >> $LOGFILE
#echo `date +%Y-%m-%dT%T%:z`"    activation_code: $ACTCODE" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    masterconfig_server: $MASTERHOST" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    proxy_server: $PROXYSERVER" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    server_name: $SERVERNAME" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    env_label: $ENVLABEL" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    loc_label: $LOCLABEL" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    role_label: $ROLELABEL" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    app_label: $APPLABEL" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    mode_type: $MODETYPE" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    ephemeral: $EPHEMERAL" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    log_traffic: $LOGTRAFFIC" >> $LOGFILE
echo `date +%Y-%m-%dT%T%:z`"    visibility_level: $VISIBILITY" >> $LOGFILE
chmod 600 $LOGFILE

#
# Setup access to Illumio package repository
#
AGENTCONFIG_FILE=/opt/illumio_ven_data/etc/agent_id.cfg
AGENTACTIVATION_FILE=/opt/illumio_ven_data/etc/agent_activation.cfg
AGENTSTATUS_SCRIPT=/opt/illumio_ven/bin/agent_status.sh
AGENTCONTROL_SCRIPT=/opt/illumio_ven/illumio-ven-ctl
PLFMSETUP_SCRIPT=/opt/illumio_ven/bin/init_Platform
STATE_SCRIPT=/opt/illumio_ven/admin/agentstate.sh

# set the umask to sane value
umask 022

#
# Check to see if we already have received our configuration.  If so, we
# are already paired
#
if [ -f $AGENTCONFIG_FILE ]
then
    echo
    echo "It looks like Illumio VEN is already installed, and is"
    echo "currently paired.  There's nothing more to do.  Exiting."
    echo
    exit_cleanup 0
fi

#
# Check to see if script is being re-invoked.  This could occur
# due to an invalid activation code being entered previously.
#
if [ -f "$AGENTSTATUS_SCRIPT" ]
then
    if [[ $0 == */install.sh ]]; then
        echo
        echo "It looks likes the Illumio VEN packages are already installed"
        echo "There's nothing more to do.  Exiting."
        echo
        exit_cleanup 0
    fi

    # Perform platform setup if needed
    if [ -x $PLFMSETUP_SCRIPT ]
    then
        echo `date +%Y-%m-%dT%T%:z`" Setting up platform ............." >> \
            $LOGFILE
        $PLFMSETUP_SCRIPT start >> $LOGFILE 2>&1
        if [ $? -ne 0 ]
        then
            echo -e "Required Linux Packages ..............FAILED\n"
            echo -e "Workload has FAILED pairing with Illumio\n"
            echo "NOTE:"
            echo "The required packages needed for operation are not installed:"
            echo
            $PLFMSETUP_SCRIPT status
            echo
            echo "Required packages are located in the following location:"
            echo "  /opt/illumio_ven/etc/extras/pkgs"
            echo
            echo "Illumio attempted to install these packages which must"
            echo "have failed:"
            echo "  /opt/illumio_ven/bin/init_Platform start"
            echo
            echo "Please resolve this issue and retry the Illumio pairing"
            echo "command or contact Illumio support at <support@illumio.com>"
            echo

            exit_cleanup 1
        fi
    fi

    if ! ensure_illumio_processes_shutdown
    then
        echo -e "Illumio Process shutdown .............FAILED\n"
        echo -e "Workload has FAILED pairing of Illumio VEN\n"
        exit_cleanup 1
    fi

    if [ -z "$TESTMODE" ]
    then
        mkdir -p `dirname "$AGENTACTIVATION_FILE"`
        echo "activation_code: $ACTCODE" > $AGENTACTIVATION_FILE
        [ $? -eq 0 ] || exit $?
        if [ `expr "$ACTCODE" : '2.*'` -gt 65 ]
        then
            echo "fingerprint: ${ACTCODE:(-64)}" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
        if [[ ! -z $MASTERHOST ]]
        then
            echo "masterconfig_server: $MASTERHOST" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
        if [[ ! -z $SERVERNAME ]]
        then
            echo "server_name: $SERVERNAME" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
        if [[ ! -z $ENVLABEL ]]
        then
            echo "env_label: $ENVLABEL" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
        if [[ ! -z $ROLELABEL ]]
        then
            echo "role_label: $ROLELABEL" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
        if [[ ! -z $LOCLABEL ]]
        then
            echo "loc_label: $LOCLABEL" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
        if [[ ! -z $APPLABEL ]]
        then
            echo "app_label: $APPLABEL" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
        if [[ ! -z $MODETYPE ]]
        then
            echo "mode_type: $MODETYPE" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
        if [[ ! -z $EPHEMERAL ]]
        then
            echo "ephemeral: $EPHEMERAL" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
        if [[ ! -z $LOGTRAFFIC ]]
        then
            echo "log_traffic: $LOGTRAFFIC" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
        if [[ ! -z $VISIBILITY ]]
        then
            echo "visibility_level: $VISIBILITY" >> $AGENTACTIVATION_FILE
            [ $? -eq 0 ] || exit $?
        fi
    fi

    if [[ $0 == */pair.sh ]]; then
        if ! ensure_illumio_processes_started
        then
            echo "Illumio Process start .............FAILED"
            echo "Workload has FAILED pairing of Illumio VEN"
            echo
            echo "NOTE:"
            echo "Illumio has been installed, but is not yet activated. Try running the following command:"
            echo
            echo "/opt/illumio_ven/illumio-ven-ctl activate --management-server $MASTERHOST --activation-code $ACTCODE"
            echo
            exit_cleanup 1
        fi
    elif [[ $0 == */prepare.sh ]]; then
        echo -e "\nWorkload has SUCCESSFULLY prepared the Illumio packages\n"
        echo "NOTE:"
        echo "The VEN has been installed with the Illumio packages and"
        echo "is prepared for activation.  Activation will occur whenever"
        echo "the VEN is rebooted or manually via the following command:"
        echo
        echo "/opt/illumio_ven/illumio-ven-ctl start"
        echo
    fi
    exit_cleanup 0
fi

# Function to setup RedHat/CentOS 5.x platforms
centos59_setup() {

    if [ ! -f /etc/ssl/certs/ca-bundle.crt ] && \
       [ -f /etc/pki/tls/certs/ca-bundle.crt ]
    then
        mkdir -p /etc/ssl
        if [ ! -d /etc/ssl/certs ] && \
           [ ! -h /etc/ssl/certs ]
        then
            pushd /etc/ssl > /dev/null 2>&1
            ln -s /etc/pki/tls/certs certs
            popd > /dev/null 2>&1
        fi
    fi

    return 0
}

PCEARCH=`uname -m`
PCEDIST=
PCEVER=

ilo_detect_redhat_version() {
    RELNAME="0.0"
    if [ -f /etc/system-release ]; then
        FILENAME="/etc/system-release"
    elif [ -f /etc/redhat-release ]; then
        FILENAME="/etc/redhat-release"
    else
        echo "$RELNAME"
        return 1
    fi

    RELNAME=$(sed "s/^.*release //g" "$FILENAME" | sed "s/ .*$//g")
    RELNAME=$(echo "$RELNAME" | awk -F. '{if (NF > 1) {print $1"."$2} else {print $1}}')

    # Update release for Amazon Linux.
    if grep -qs Amazon "$FILENAME"; then
        # Supported: 2023 2 2018.03 2017.09 2017.03 2016.09 2016.03 2015.09
        #            2015.03 2014.09 2014.03 2013.09 2013.03 2012.09
        # Unsupported: 2012.03 2011.09
        PATTERN="^2023(\.[0-9]+)?$"
        if [[ $RELNAME == 201[2-8].* ]] && [ "$RELNAME" != "2012.03" ]; then
            # Amazon Linux 1 needs RHEL 6 VEN.
            RELNAME="6.0"
        elif [ "$RELNAME" = "2" ]; then
            # Amazon Linux 2 needs RHEL 7 VEN.
            RELNAME="7.0"
        elif [[ $RELNAME =~ $PATTERN ]]; then
            # Amazon Linux 2023 or 2023.* needs RHEL 9 VEN.
            RELNAME="9.0"
        else
            RELNAME="0.0"
        fi
    elif grep -qs "Virtuozzo Hybrid Infrastructure" "$FILENAME"; then
        if [[ $RELNAME == 5.* ]]; then
            RELNAME="7.0"
        else
            RELNAME="0.0"
        fi
    fi

    echo "$RELNAME"
}

#
# SETUP for CentOS and Amazon and Red Hat
#
grep -qs Amazon /etc/system-release || \
grep -qs CentOS /etc/redhat-release || \
grep -qs AlmaLinux /etc/redhat-release || \
grep -qs CloudLinux /etc/redhat-release || \
grep -qs Rocky /etc/redhat-release || \
grep -qs Scientific /etc/redhat-release || \
grep -qs Virtuozzo /etc/redhat-release || \
grep -qs "Red Hat" /etc/redhat-release
if [ $? -eq 0 ]
then
    PCEDIST="CentOS"
    PCEVER="$(ilo_detect_redhat_version)"
    MAJOR=$(echo "$PCEVER" | awk -F. '{print $1}')

    if [ "$MAJOR" == "5" ]
    then
        centos59_setup
        # Verify certificates config for RedHat/CentOS 5.x platforms
        if [ ! -f /etc/ssl/certs/ca-bundle.crt ]
        then
            echo -e "Required ssl certificates ............FAILED\n"
            echo -e "Workload has FAILED installation of Illumio packages\n"
            echo "NOTE:"
            echo "Required ssl certificate /etc/ssl/certs/ca-bundle.crt not"
            echo "detected on the workload.  Illumio requires that this file"
            echo "exist.  Normally it is located in the following location:"
            echo "  /etc/pki/tls/certs/ca-bundle.crt"
            echo
            echo "Illumio attempted to provide a link to this location which"
            echo "must have failed:"
            echo "  cd /etc/ssl; ln -s /etc/pki/tls/certs certs"
            echo
            echo "Please resolve this issue and retry the Illumio pairing command"
            echo "or contact Illumio support at <support@illumio.com>"
            echo
            echo `date +%Y-%m-%dT%T%:z`" No CA certificate found" >> \
                $LOGFILE
            exit_cleanup 1
        fi
    fi
fi

#
# SETUP for Ubuntu
#
grep -qs Ubuntu /etc/lsb-release
if [ $? -eq 0 ]
then
    if [ -f /etc/os-release ]; then
        VERSION=`grep "^VERSION_ID=" /etc/os-release | \
                 awk -F= '{gsub(/"/, "", $2); print $2 }'`
    elif [ -f /etc/lsb-release ]; then
        VERSION=`grep "^DISTRIB_RELEASE=" /etc/lsb-release | \
                 awk -F= '{print $2}'`
    fi
    PCEDIST="Ubuntu"
    PCEVER="$VERSION"
fi

#
# SETUP for Debian
#
grep -qs Debian /etc/os-release
if [ $? -eq 0 ]
then
    PCEDIST="Debian"
    PCEVER=$(cat /etc/debian_version)
fi

#
# SETUP for SuSE Linux
#
grep -qs SUSE /etc/SuSE-release ||
grep -qs SUSE /etc/os-release
if [ $? -eq 0 ]
then
    if [ -f /etc/os-release ]; then
        VERSION=`grep "^VERSION_ID=" /etc/os-release | \
                 awk -F= '{gsub(/"/, "", $2); print $2 }'`
    elif [ -f /etc/SuSE-release ]; then
        VERSION=`grep ^VERSION /etc/SuSE-release | awk '{print $3}'`
        PATCH=`grep ^PATCHLEVEL /etc/SuSE-release | awk '{print $3}'`
    fi
    if [[ $VERSION == 42* ]]
    then
        # openSUSE 42 = SUSE 12
        VERSION=$(echo "$VERSION" | sed 's/^42/12/')
    fi
    if [ ! -z "$PATCH" ]
    then
        VERSION="$VERSION.$PATCH"
    fi

    PCEDIST="SUSE"
    PCEVER="$VERSION"
fi

#
# SETUP for MacOS Darwin
#
if [ "$IS_MACOS" = true ]
then
    OS_VERSION=$(sw_vers -productVersion)
    OS_MAJOR_VERSION=$(echo $OS_VERSION | awk -F . '{print $1}')
    OS_MINOR_VERSION=$(echo $OS_VERSION | awk -F . '{print $2}')

    PCEDIST="macOS"
    PCEVER="$OS_MAJOR_VERSION.$OS_MINOR_VERSION"
    PCEARCH="universal"
fi

# Verify our OS platform
if [ -z "$PCEDIST" ]
then
    echo -e "Detecting supported OS platform ......FAILED\n"
    echo -e "Workload has FAILED pairing with Illumio\n"
    echo `date +%Y-%m-%dT%T%:z`" Unable to detect OS platform" >> $LOGFILE
    exit_cleanup 1
fi

echo
echo    "             Installing Illumio"
echo    "             ------------------"

#
# First download software, this is the same for any OS other than
# we have to tell the PCE what our OS is.
#
echo -e "Retrieving Illumio Packages [$PCEARCH][$PCEDIST][$PCEVER] .........."
echo `date +%Y-%m-%dT%T%:z`" Retrieve Packages [$PCEARCH][$PCEDIST][$PCEVER] ....." >> $LOGFILE

# Download package
TMPBASE="/opt/illumio_ven_data/tmp"
mkdir -p "${TMPBASE}"
if [ $? -ne 0 ]
then
  echo -e "Unable to create ${TMPBASE} directory\n"
  echo `date +%Y-%m-%dT%T%:z`" Unable to create ${TMPBASE} directory" >> $LOGFILE
  exit_cleanup 1
fi
if [ ! -d "$TMPBASE" ]; then
  echo "pair.sh: Temporary directory does not exist, exiting [$TMPBASE]."
  exit_cleanup 1
fi
if [ ! -d "$PWD" ]; then
  echo "Invalid current working directory, changing to \"$TMPBASE\"."
  cd "$TMPBASE" >/dev/null 2>&1
  if [ "$PWD" != "$TMPBASE" ]; then
    echo "Failed to change directory to \"$TMPBASE\", exiting."
    exit_cleanup 1
  fi
else
  # Outside chance we are in a directory that was deleted and later re-created
  cd "$PWD" >/dev/null 2>&1
fi

TMPFILE="${TMPBASE}/illumio_tmp_software_$(date +%s)"
TMPHEADERS="${TMPBASE}/illumio_tmp_headers_$(date +%s)"
if [ "$IS_MACOS" = true ]; then
    BASIC_CRED=`echo -n "agent_0:${ACTCODE}" | base64`
    nscurl ${CURL_OPTIONS} -H "Authorization: Basic $BASIC_CRED" --dump-header "${TMPHEADERS}" -o "${TMPFILE}" \
        "https://${MASTERHOST}/api/v27/software/ven/image?architecture=${PCEARCH}&distribution=${PCEDIST}&version=${PCEVER}"
    STATUS_LINE=`grep -E "^HTTP/(1\.1|2|2\.0)" ${TMPHEADERS}`
    STATUS_LINE_REGEX="^HTTP/(1\.1|2|2\.0)[[:space:]]+([1-9][0-9]{2})[[:space:]]*"
    [[ "$STATUS_LINE" =~ $STATUS_LINE_REGEX ]]
    HTTPCODE=${BASH_REMATCH[2]}
else
    HTTPCODE=$(curl --tlsv1 ${CURL_OPTIONS} \
    "https://${MASTERHOST}/api/v27/software/ven/image?architecture=${PCEARCH}&distribution=${PCEDIST}&version=${PCEVER}" \
    --basic --user "agent_0:${ACTCODE}" --dump-header "${TMPHEADERS}" -o "${TMPFILE}" --silent --write-out '%{http_code}')
fi

if [ $HTTPCODE -lt 200 ] || [ $HTTPCODE -gt 299 ]
then
  echo -e "Illumio Package download .........FAILED\n"
  echo `date +%Y-%m-%dT%T%:z`" Package download failed" >> $LOGFILE
  if [ $HTTPCODE -eq 406 ]
  then
    # 406 will give us a useful error
    MSG=$(cat "${TMPFILE}")
    echo -e "Server response: $MSG\n"
    echo `date +%Y-%m-%dT%T%:z`" Server response: $MSG" >> $LOGFILE
  fi
  rm -f "${TMPFILE}"
  rm -f "${TMPHEADERS}"
  exit_cleanup 1
fi

# Grab our sha256 and filename from the headers. Note these have \r in them so make that an awk delimiter also
SHA256="$(cat "${TMPHEADERS}" | grep -i ^X-SHA256 | awk -F': |\r' {'print $2'})"
TMPFN="$(cat "${TMPHEADERS}" | grep -i ^Content-Disposition | awk -F'filename=|\r' {'print $2'})"

if [ -z "${SHA256}" ] || [ -z "${TMPFN}" ]; then
    MSG=$(cat "${TMPHEADERS}")
    echo -e "Failed to parse response headers:\n$MSG\n"
    echo -e `date +%Y-%m-%dT%T%:z`" Failed to parse response headers:\n$MSG\n" >> $LOGFILE
    rm -f "${TMPFILE}"
    rm -f "${TMPHEADERS}"
    exit_cleanup 1
fi
rm -f "${TMPHEADERS}"
FILENAME="${TMPBASE}/${TMPFN}"

# Rename the file. Probably not really necessary but ensures the desired file extension.
mv "${TMPFILE}" "${FILENAME}"

# Validate the sha256
echo -e "Validating sha256 ................."
echo `date +%Y-%m-%dT%T%:z`" Verifying Packages ....." >> $LOGFILE
NEWSHA256=`get_sha256 "${FILENAME}"`
if [ "$NEWSHA256" = "notfound" ]; then
  MSG="Unable to verify sha256 sum, sha256sum, gsha256sum, openssl, or shasum required but not found in PATH."
  echo "${MSG}"
  echo `date +%Y-%m-%dT%T%:z`" ${MSG}" >> $LOGFILE
  rm -f "$FILENAME"
  exit_cleanup 1
fi

if [ "$NEWSHA256" != "$SHA256" ]
then
    echo -e "Illumio Package verification .........FAILED\n"
    echo `date +%Y-%m-%dT%T%:z`" Package verification failed" >> $LOGFILE
    rm -f "$FILENAME"
    exit_cleanup 1
fi

#
# Install packages
#
echo -e "Installing Illumio Packages .........."
echo `date +%Y-%m-%dT%T%:z`" Install Packages ....." >> $LOGFILE
EXPECTED_VERSION=
INSTALLED_VERSION=
INSTALL_RET=
if [ "$PCEDIST" == "CentOS" ]
then
    # Install our package and any dependencies
    EXPECTED_VERSION=`rpm --nosignature -qp --queryformat '%{VERSION}-%{RELEASE}' "${FILENAME}" 2>/dev/null`
    VEN_MANAGEMENT_SERVER=${MASTERHOST} VEN_PROXY_SERVER=${PROXYSERVER} \
        yum -y --nogpgcheck localinstall "${FILENAME}" >> $LOGFILE 2>&1
    INSTALL_RET=$?
    if [ $INSTALL_RET -ne 0 ]
    then
        VEN_MANAGEMENT_SERVER=${MASTERHOST} VEN_PROXY_SERVER=${PROXYSERVER} \
            rpm -ivh "${FILENAME}" >> $LOGFILE 2>&1
        INSTALL_RET=$?
    fi
    INSTALLED_VERSION=`rpm -q --queryformat '%{VERSION}-%{RELEASE}' illumio-ven 2>/dev/null`
elif [ "${PCEDIST}" == "Ubuntu" ] && [ ${PCEVER%.*} -ge 16 ]
then
    # Install our package on Ubuntu Xenial and newer where we can
    # use apt to install dependencies.
    EXPECTED_VERSION=`dpkg-deb -f "${FILENAME}" Version`
    MSG="Installing on ${PCEDIST} ${PCEVER} with automatic dependency resolution..."
    echo "${MSG}"
    echo `date +%Y-%m-%dT%T%:z`" ${MSG}" >> $LOGFILE
    VEN_MANAGEMENT_SERVER=${MASTERHOST} VEN_PROXY_SERVER=${PROXYSERVER} \
        apt-get --assume-yes install "${FILENAME}" >> $LOGFILE 2>&1
    INSTALL_RET=$?
    INSTALLED_VERSION=`dpkg-query --showformat='${Version}' --show illumio-ven`
elif [ "$PCEDIST" == "Ubuntu" ] || [ "$PCEDIST" == "Debian" ]
then
    # Install our package on older Ubuntu and Debian where apt can't
    # install a local package. Attempt manual dependency resolution
    # if necessary.
    EXPECTED_VERSION=`dpkg-deb -f "${FILENAME}" Version`
    MSG="Installing on ${PCEDIST} ${PCEVER} with manual dependency resolution..."
    echo "${MSG}"
    echo `date +%Y-%m-%dT%T%:z`" ${MSG}" >> $LOGFILE
    VEN_MANAGEMENT_SERVER=${MASTERHOST} VEN_PROXY_SERVER=${PROXYSERVER} \
        dpkg -i  "${FILENAME}" >> $LOGFILE 2>&1
    INSTALL_RET=$?
    if [ $INSTALL_RET -ne 0 ]
    then
        # Likely a dependency issue, attempt to brute force install
        # dependencies and retry.
        DEPENDENCIES=`dpkg -I "${FILENAME}"  | grep 'Depends: ' | awk -F: {'print $2'} | sed 's/,/ /g'`
        MSG="Install error detected. Attempting manual dependency resolution and retrying [$DEPENDENCIES]."
        echo "${MSG}"
        echo `date +%Y-%m-%dT%T%:z`" ${MSG}" >> $LOGFILE
        apt-get install --assume-yes --no-install-recommends --no-upgrade ${DEPENDENCIES} >> $LOGFILE 2>&1
        VEN_MANAGEMENT_SERVER=${MASTERHOST} VEN_PROXY_SERVER=${PROXYSERVER} \
            dpkg -i  "${FILENAME}" >> $LOGFILE 2>&1
        INSTALL_RET=$?
    else
        MSG="No dependency resulution needed."
        echo "${MSG}"
        echo `date +%Y-%m-%dT%T%:z`" ${MSG}" >> $LOGFILE
    fi
    INSTALLED_VERSION=`dpkg-query --showformat='${Version}' --show illumio-ven`
elif [ "$PCEDIST" == "SUSE" ]
then
    # Install our package and any dependencies
    EXPECTED_VERSION=`rpm --nosignature -qp --queryformat '%{VERSION}-%{RELEASE}' "${FILENAME}" 2>/dev/null`
    VEN_MANAGEMENT_SERVER=${MASTERHOST} VEN_PROXY_SERVER=${PROXYSERVER} \
        zypper --no-gpg-checks --non-interactive install "${FILENAME}" >> $LOGFILE 2>&1
    INSTALL_RET=$?
    INSTALLED_VERSION=`rpm -q --queryformat '%{VERSION}-%{RELEASE}' illumio-ven 2>/dev/null`
elif [ "$PCEDIST" == "macOS" ]
then
    # extract upgrade version from package file
    pushd $TMPBASE > /dev/null 2>&1
    xar -xf "${FILENAME}" Distribution
    # For now, check the version of our first package in our "Distribution".
    # We can add additional packages later when we add more.
    EXPECTED_VERSION=$(cat Distribution | grep 'pkg-ref.*id=.*version=' | head -n1 | awk -F"\"" '{ print $4 }')
    PKG_IDENTIFIER=$(cat Distribution | grep 'pkg-ref.*id=.*version=' | head -n1 | awk -F"\"" '{ print $2 }')
    rm Distribution
    popd > /dev/null 2>&1

    # Install our package
    installer -pkg "${FILENAME}" -target / >> $LOGFILE 2>&1
    INSTALL_RET=$?
    # extract version from installer database
    INSTALLED_VERSION=$(pkgutil --pkg-info ${PKG_IDENTIFIER} | awk '/version/ { print $2 }')
else
    # Bug, OS not set right
    echo -e "Illumio Package installation .........FAILED (Unknown OS: $PCEDIST)\n"
    echo `date +%Y-%m-%dT%T%:z`" Package installation failed, unknown OS ($PCEDIST)" >> $LOGFILE
    rm -f "$FILENAME"
    exit_cleanup 1
fi

echo EXPECTED_VERSION: $EXPECTED_VERSION
echo INSTALLED_VERSION: $INSTALLED_VERSION
if [ $INSTALL_RET -ne 0 ]
then
    echo -e "Illumio Package installation .........FAILED\n"
    echo -e "Workload has FAILED pairing with Illumio\n"
    echo -e "See $LOGFILE for more details\n"
    echo `date +%Y-%m-%dT%T%:z`" Package installation failed" >> \
        $LOGFILE

    rm -f "$FILENAME"
    exit_cleanup 1
fi

# Most of the install tools do not return an error code on seemingly
# obvious errors like a bad filename. So we attempt to verify the
# version installed is what we expect also. Note it isn't 100%
# clear if certain failures in post install would get caught in all
# cases or not.
if [ -z $EXPECTED_VERSION ] || [ -z $INSTALLED_VERSION ] || [ "${EXPECTED_VERSION}" != "${INSTALLED_VERSION}" ]
then
    echo -e "Illumio install validation .........FAILED\n"
    echo -e "Workload has FAILED pairing with Illumio\n"
    echo -e "See $LOGFILE for more details\n"
    echo `date +%Y-%m-%dT%T%:z`" Package install validation failed" >> \
        $LOGFILE

    rm -f "$FILENAME"
    exit_cleanup 1

fi

# Remove our installation file
rm -f "$FILENAME"

# Verify installation
if [ ! -f "$AGENTSTATUS_SCRIPT" ]
then
    echo -e "Illumio Package verification .........FAILED\n"
    echo -e "Workload has FAILED pairing with Illumio\n"
    echo `date +%Y-%m-%dT%T%:z`" Unable to locate $AGENTSTATUS_SCRIPT" >> \
        $LOGFILE

    exit_cleanup 1
fi

#
# Trigger activation by creating AGENTACTIVATION_FILE
#
# Invoke agent status check before finishing
#
# Perform platform setup if needed
if [ -x $PLFMSETUP_SCRIPT ]
then
    echo `date +%Y-%m-%dT%T%:z`" Setting up platform ............." >> \
        $LOGFILE
    $PLFMSETUP_SCRIPT start >> $LOGFILE 2>&1
    if [ $? -ne 0 ]
    then
        echo -e "Required Linux Packages ..............FAILED\n"
        echo -e "Workload has FAILED pairing with Illumio\n"
        echo "NOTE:"
        echo "The required packages needed for operation are not installed:"
        echo
        $PLFMSETUP_SCRIPT status
        echo
        echo "Required packages are located in the following location:"
        echo "  /opt/illumio_ven/etc/extras/pkgs"
        echo
        echo "Illumio attempted to install these packages which must"
        echo "have failed:"
        echo "  /opt/illumio_ven/bin/init_Platform start"
        echo
        echo "Please resolve this issue and retry the Illumio pairing"
        echo "command or contact Illumio support at <support@illumio.com>"
        echo

        exit_cleanup 1
    fi
fi

if [ -z $TESTMODE ] && [[ $0 != */install.sh ]]
then
    mkdir -p `dirname "$AGENTACTIVATION_FILE"`
    echo "activation_code: $ACTCODE" > $AGENTACTIVATION_FILE
    if [ `expr "$ACTCODE" : '2.*'` -gt 65 ]
    then
        echo "fingerprint: ${ACTCODE:(-64)}" >> $AGENTACTIVATION_FILE
    fi
    if [[ ! -z $MASTERHOST ]]
    then
        echo "masterconfig_server: $MASTERHOST" >> $AGENTACTIVATION_FILE
    fi
    if [[ ! -z $SERVERNAME ]]
    then
        echo "server_name: $SERVERNAME" >> $AGENTACTIVATION_FILE
    fi
    if [[ ! -z $ENVLABEL ]]
    then
        echo "env_label: $ENVLABEL" >> $AGENTACTIVATION_FILE
    fi
    if [[ ! -z $ROLELABEL ]]
    then
        echo "role_label: $ROLELABEL" >> $AGENTACTIVATION_FILE
    fi
    if [[ ! -z $LOCLABEL ]]
    then
        echo "loc_label: $LOCLABEL" >> $AGENTACTIVATION_FILE
    fi
    if [[ ! -z $APPLABEL ]]
    then
        echo "app_label: $APPLABEL" >> $AGENTACTIVATION_FILE
    fi
    if [[ ! -z $MODETYPE ]]
    then
        echo "mode_type: $MODETYPE" >> $AGENTACTIVATION_FILE
    fi
    if [[ ! -z $EPHEMERAL ]]
    then
        echo "ephemeral: $EPHEMERAL" >> $AGENTACTIVATION_FILE
    fi
    if [[ ! -z $LOGTRAFFIC ]]
    then
        echo "log_traffic: $LOGTRAFFIC" >> $AGENTACTIVATION_FILE
    fi
    if [[ ! -z $VISIBILITY ]]
    then
        echo "visibility_level: $VISIBILITY" >> $AGENTACTIVATION_FILE
    fi

    # Fix permissions on activation file
    NPUSER=
    NPGROUP=
    if [ -f /opt/illumio_ven/runtime_env.yml ]; then
        NPUSER=`grep "^ven_non_privileged_user:" /opt/illumio_ven/runtime_env.yml | \
              awk -F: '{print $2}' | sed "s/[ ${TAB}]//g"`
        NPGROUP=`id -g "$NPUSER"`
    fi
    if [ -z "$NPUSER" ] || [ -z "$NPGROUP" ]; then
        echo `date +%Y-%m-%dT%T%:z`" Unable to set activation permissions" >> $LOGFILE
        exit_cleanup 1
    fi
    chown $NPUSER:$NPGROUP "$AGENTACTIVATION_FILE"
    chmod 640 "$AGENTACTIVATION_FILE"
fi

if [[ $0 == */pair.sh ]]; then
    if [ "$PCEDIST" == "macOS" ]; then
        # macOS new security update breaks launchctl setenv.
        # no way to pass argument to the installer.
        # do normal activation here.
        /opt/illumio_ven/illumio-ven-ctl activate --management-server $MASTERHOST --activation-code $ACTCODE
        exit_cleanup $?
    fi

    echo -e "Starting Illumio processes ................."
    /opt/illumio_ven/illumio-ven-ctl start

    if [ $? -ne 0 ]; then
        echo -e "Illumio process startup .........FAILED\n"
        echo `date +%Y-%m-%dT%T%:z`" Illumio process startup FAILED">> $LOGFILE
        exit_cleanup 1
    fi

    echo -e "Pairing with Illumio ................."
    . $AGENTSTATUS_SCRIPT
    if [ $? -ne 0 ]; then
        echo `date +%Y-%m-%dT%T%:z`" Pairing failed" >> $LOGFILE
        exit_cleanup 1
    fi
elif [[ $0 == */prepare.sh ]]; then
    echo -e "\nWorkload has SUCCESSFULLY prepared the Illumio packages\n"
    echo "NOTE:"
    echo "The VEN has been installed with the Illumio packages and"
    echo "is prepared for activation.  Activation will occur whenever"
    echo "the VEN is rebooted or manually via the following command:"
    echo
    echo "/opt/illumio_ven/illumio-ven-ctl start"
    echo
else
    echo -e "\nWorkload has SUCCESSFULLY installed the Illumio packages\n"
fi

echo `date +%Y-%m-%dT%T%:z`" Illumio successfully installed" >> $LOGFILE
exit_cleanup 0
