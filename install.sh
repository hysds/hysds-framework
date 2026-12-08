#!/bin/bash
BASE_PATH=$(dirname "${BASH_SOURCE}")
BASE_PATH=$(cd "${BASE_PATH}"; pwd)


# turn on extglob
shopt -s extglob


cmdname=$(basename $0)


echoerr() { echo "$@" 1>&2; }


usage() {
  cat << USAGE >&2
Usage:
    $cmdname <component>
    -d | --dev
                                Development mode installation; install master branch of all repos instead
                                of official releases
    -r RELEASE | --release=RELEASE
                                Release tag to use for installation; without this option specified, a list
                                of releases will be printed and the installation stops
    -k GIT_OAUTH_TOKEN | --token=GIT_OAUTH_TOKEN
                                OAuth token to use to authenticate
    -h | --help                 Print help
    -t | --test                 Install test HySDS component, e.g. $HOME/mozart-test instead of $HOME/mozart
    COMPONENT                   <component>: mozart | grq | metrics | verdi
USAGE
  exit 1
}


link_repo() {
  cd $1
  PACKAGE=$2
  PACKAGE_DIR=${PACKAGE}-*
  ln -sf $PACKAGE_DIR $PACKAGE
}


install_repo() {
  cd $1
  PACKAGE=$2
  PACKAGE_DIR=${PACKAGE}-*
  link_repo $1 $2
  cd $OPS/$PACKAGE
  pip install -e .
  if [ "$?" -ne 0 ]; then
    echo "Failed to run 'pip install -e .' for $PACKAGE."
    exit 1
  fi
}


clone_dev_repo() {
  cd $1
  PACKAGE=$2
  GIT_URL=$3
  BRANCH=$4
  if [ ! -z ${BRANCH} ]; then
    git clone --single-branch -b $BRANCH $GIT_URL $PACKAGE
  else
    git clone $GIT_URL $PACKAGE
  fi
  if [ "$?" -ne 0 ]; then
    echo "Failed to clone $GIT_URL."
    exit 1
  fi
}


install_dev_repo() {
  cd $1
  PACKAGE=$2
  GIT_URL=$3
  BRANCH=$4
  if [ ! -z ${BRANCH} ]; then
    clone_dev_repo $1 $PACKAGE $GIT_URL $BRANCH
  else
    clone_dev_repo $1 $PACKAGE $GIT_URL
  fi
  cd $OPS/$PACKAGE
  pip install -e .
  if [ "$?" -ne 0 ]; then
    echo "Failed to run 'pip install -e .' for $PACKAGE."
    exit 1
  fi
}


install_hysds_ui() {
  OPS=$1
  PACKAGE=$2
  cd $OPS/$PACKAGE
  npm install --silent
  if [ "$?" -ne 0 ]; then
    echo "Failed to run 'npm install --silent' for $PACKAGE."
    exit 1
  fi
}


move_and_link_repo() {
  cd $1
  PACKAGE=$2
  NEW_DIR=$3
  PACKAGE_DIR=${PACKAGE}-*
  mv $PACKAGE_DIR $NEW_DIR/
  cd $NEW_DIR
  ln -sf $PACKAGE_DIR $PACKAGE
}


# unset environment variables
unset DIR_POST
unset DEV
unset RELEASE
unset GIT_OAUTH_TOKEN


# process arguments
while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h)
      usage
      shift 1
      ;;
    --test|-t)
      DIR_POST="-test"
      shift 1
      ;;
    -d)
      DEV=1
      shift 1
      ;;
    --dev)
      DEV=1
      shift 1
      ;;
    -r)
      RELEASE="$2"
      if [[ $RELEASE == "" ]]; then break; fi
      shift 2
      ;;
    --release=*)
      RELEASE="${1#*=}"
      shift 1
      ;;
    -k)
      GIT_OAUTH_TOKEN="$2"
      if [[ $GIT_OAUTH_TOKEN == "" ]]; then break; fi
      shift 2
      ;;
    --token=*)
      GIT_OAUTH_TOKEN="${1#*=}"
      shift 1
      ;;
    mozart|metrics|verdi)
      COMPONENT="$1"
      HYSDS_DIR="$1"
      shift 1
      ;;
    grq)
      COMPONENT="$1"
      HYSDS_DIR="sciflo"
      shift 1
      ;;
    *)
      echoerr "Unknown argument: $1"
      usage
    ;;
  esac
done


# check if both -d and -r were specified
if [ ! -z ${DEV+x} ] && [ ! -z ${RELEASE+x} ]; then
  echoerr "Error: Cannot specify -r/--release and -d/--dev options together."
  usage
fi


# check component is defined
if [[ "$COMPONENT" == "" ]]; then
  echoerr "Error: you need to provide the HySDS component."
  usage
fi


# installation dir for HySDS
INSTALL_DIR=$HOME/${HYSDS_DIR}${DIR_POST}
echo "HySDS install directory set to $INSTALL_DIR"


# source bash profile to ensure virtualenv is found
if [ -e "$HOME/.bash_profile" ]; then
  source $HOME/.bash_profile
fi


# create virtualenv if not found
# Specify --no-setuptools option to create virtual environment without installing
# setuptools in the event we have to pin to a specific version
if [ ! -e "$INSTALL_DIR/bin/activate" ]; then
  virtualenv --system-site-packages $INSTALL_DIR
  echo "Created virtualenv at $INSTALL_DIR."
fi


# source virtualenv
source $INSTALL_DIR/bin/activate


# Combining installs in case we have to pin setuptools in the future
# contourpy 1.4.0 (released 2026-09-11) requires numpy>=2.0. numpy 2.0 removed
# np.float_, which the pinned elasticsearch 7.13.4 client references at import
# time in its serializer, so every component that imports hysds.es_util fails to
# load. Stopgap pin to hold numpy below 2.0 until the ES client usage is fixed.
pip install -U pip "setuptools<80.0.0" "numpy<2.0" "contourpy<1.4.0"

# Need to install backoff due to download_assets needing it
pip install backoff


# to force re-install of dependencies, use --ignore-installed
if [ ! -e "$INSTALL_DIR/bin/supervisord" ]; then
  pip install supervisor
fi


# create etc directory
if [ ! -d "$INSTALL_DIR/etc" ]; then
  mkdir $INSTALL_DIR/etc
fi


# create log directory
if [ ! -d "$INSTALL_DIR/log" ]; then
  mkdir $INSTALL_DIR/log
fi


# create run directory
if [ ! -d "$INSTALL_DIR/run" ]; then
  mkdir $INSTALL_DIR/run
fi


# set github API urls
if [[ "$GIT_OAUTH_TOKEN" == "" ]]; then
  GIT_URL="https://github.com"
  API_URL="https://api.github.com"
else
  GIT_URL="https://${GIT_OAUTH_TOKEN}@github.com"
  API_URL="https://${GIT_OAUTH_TOKEN}@api.github.com"
fi


# set hysds-framework API url
REL_API_URL="${API_URL}/repos/hysds/hysds-framework/releases"


# get all releases
declare -A rels
for i in `${BASE_PATH}/query_releases.py $REL_API_URL`; do
  rel_id=`echo $i | awk 'BEGIN{FS="|"}{print $1}'`
  rel_tag=`echo $i | awk 'BEGIN{FS="|"}{print $2}'`
  rels[$rel_tag]+=$rel_id
done


# print release if not specified
if [ -z ${DEV+x} ] && [ -z ${RELEASE+x} ]; then
  echo "No release specified or development mode not set."
  echo "Use -d | --dev to install development mode or use -r RELEASE | --release=RELEASE"
  echo "to install a specific release. Listing available releases:"
  for tag in "${!rels[@]}"; do
    echo "$tag"
  done | sort
  exit 0
fi


# create ops directory
OPS="$INSTALL_DIR/ops"
if [ ! -d "$OPS" ]; then
  mkdir $OPS
fi
cd $OPS
  
  
# install dev environment
if [[ "$DEV" == 1 ]]; then
  # clone prov_es package
  install_dev_repo $OPS prov_es https://github.com/hysds/prov_es.git
  
  
  # clone osaka package
  pip install -U pyasn1
  pip install -U pyasn1-modules
  pip install -U python-dateutil
  install_dev_repo $OPS osaka https://github.com/hysds/osaka.git
  
  
  # clone hysds_commons package
  install_dev_repo $OPS hysds_commons https://github.com/hysds/hysds_commons.git
  
  
  # clone hysds package
  cd $OPS
  PACKAGE=hysds
  clone_dev_repo $OPS $PACKAGE https://github.com/hysds/hysds.git HC-672
  cd $OPS/$PACKAGE
  pip install -e .
  if [ "$?" -ne 0 ]; then
    echo "Failed to run 'pip install -e .' for $PACKAGE."
    exit 1
  fi
  
  
  # clone sciflo package
  install_dev_repo $OPS sciflo https://github.com/hysds/sciflo.git
  
  
  # clone chimera package
  install_dev_repo $OPS chimera https://github.com/hysds/chimera.git
  
  
  # clone mozart package
  install_dev_repo $OPS mozart https://github.com/hysds/mozart.git HC-681
  
  
  # clone sdscli package
  install_dev_repo $OPS sdscli https://github.com/hysds/sdscli.git HC-671_HC-672
  
  
  # clone grq2 package
  install_dev_repo $OPS grq2 https://github.com/hysds/grq2.git HC-681
  
  
  # clone pele package
  install_dev_repo $OPS pele https://github.com/hysds/pele.git


  # clone hysds_ui package
  clone_dev_repo $OPS hysds_ui https://github.com/hysds/hysds_ui.git
  
  
  # clone spyddder-man package
  clone_dev_repo $OPS spyddder-man https://github.com/hysds/spyddder-man.git
  
  
  # clone lightweight-jobs package
  clone_dev_repo $OPS lightweight-jobs https://github.com/hysds/lightweight-jobs.git
  
  
  # clone container-builder package
  clone_dev_repo $OPS container-builder https://github.com/hysds/container-builder.git
  
  
  # clone s3-bucket-listing package
  clone_dev_repo $OPS s3-bucket-listing https://github.com/hysds/s3-bucket-listing.git
  
  
  # clone hysds-dockerfiles package
  clone_dev_repo $OPS hysds-dockerfiles https://github.com/hysds/hysds-dockerfiles.git
  
  
  # clone hysds-cloud-functions package
  clone_dev_repo $OPS hysds-cloud-functions https://github.com/hysds/hysds-cloud-functions.git

  # download latest develop verdi image
  if [[ "$COMPONENT" == "mozart" ]]; then
    ${BASE_PATH}/download_latest.py $API_URL hysds hysds-dockerfiles -o ${INSTALL_DIR}/pkgs -r "^hysds-verdi-develop"
  fi
else
  # print release if not specified
  if [[ "$RELEASE" == "" ]]; then
    echo "No release specified. Use -r RELEASE | --release=RELEASE to install a specific release."
    echo "Listing available releases:"
    for tag in "${!rels[@]}"; do
      echo "$tag"
    done | sort
    exit 0
  fi

  # verify release exists
  if [[ "${rels[$RELEASE]}" == "" ]]; then
    echoerr "Error: release $RELEASE doesn't exist."
    usage
  fi
  
  
  # download all assets for a release and untar
  declare -A assets
  for i in `${BASE_PATH}/query_releases.py $REL_API_URL -r $RELEASE`; do
    as_name=`echo $i | awk 'BEGIN{FS="|"}{print $1}'`
    as_url=`echo $i | awk 'BEGIN{FS="|"}{print $2}'`

    # skip verdi docker image
    if [[ "$as_name" =~ ^hysds-verdi && "$COMPONENT" != "mozart" ]]; then
      continue
    fi

    assets[$as_name]+=$as_url
    if [[ "$GIT_OAUTH_TOKEN" == "" ]]; then
        #echo wget --max-redirect=10 --header="Accept: application/octet-stream" \
        #     -O $as_name $as_url
        ${BASE_PATH}/download_asset.py $as_url $as_name
    else
        #echo wget --max-redirect=10 --header="Accept: application/octet-stream" \
        #     --header="Authorization: token $GIT_OAUTH_TOKEN" \
        #     -O $as_name $as_url
        ${BASE_PATH}/download_asset.py $as_url $as_name --token $GIT_OAUTH_TOKEN
    fi
    if [ "$?" -ne 0 ]; then
      echo "Failed to download asset $as_url."
      exit 1
    fi
    # move hysds-verdi release to pkgs
    if [[ $as_name == hysds-verdi* ]]; then
      mkdir -p $INSTALL_DIR/pkgs
      mv hysds-verdi*.tar.gz $INSTALL_DIR/pkgs/
      continue
    fi
    tar xvfz $as_name
  done
  rm -rf *.tar.gz
  
  
  # export latest prov_es package
  install_repo $OPS prov_es
  
  
  # export latest osaka package
  pip install -U pyasn1
  pip install -U pyasn1-modules
  pip install -U python-dateutil
  install_repo $OPS osaka
  
  
  # export latest hysds_commons package
  install_repo $OPS hysds_commons
  
  
  # export latest hysds package
  cd $OPS
  PACKAGE=hysds
  PACKAGE_DIR=${PACKAGE}-!(dockerfiles*|cloud-functions*|ops-bot*)
  ln -sf $PACKAGE_DIR $PACKAGE
  cd $OPS/$PACKAGE
  pip install -e .
  if [ "$?" -ne 0 ]; then
    echo "Failed to run 'pip install -e .' for $PACKAGE."
    exit 1
  fi
  
  
  # export latest sciflo package
  install_repo $OPS sciflo
  
  
  # export latest chimera package
  install_repo $OPS chimera
  
  
  # export latest mozart package
  install_repo $OPS mozart
  
  
  # export latest sdscli package
  install_repo $OPS sdscli
  
  
  # export latest grq2 package
  install_repo $OPS grq2
  
  
  # export latest pele package
  install_repo $OPS pele


  # export latest hysds_ui package
  link_repo $OPS hysds_ui
  
  
  # export latest spyddder-man package
  link_repo $OPS spyddder-man
  
  
  # export latest lightweight-jobs package
  link_repo $OPS lightweight-jobs
  
  
  # export latest container-builder package
  link_repo $OPS container-builder
  
  
  # export latest s3-bucket-listing package
  link_repo $OPS s3-bucket-listing
  
  
  # export latest hysds-dockerfiles package
  link_repo $OPS hysds-dockerfiles
  
  
  # export latest hysds-cloud-functions package
  link_repo $OPS hysds-cloud-functions
fi

# additional tasks if installing mozart component
if [[ "$COMPONENT" == "mozart" ]]; then
  # download hysds core packages and docker registry image if mozart
  ${BASE_PATH}/download_latest.py $API_URL hysds lightweight-jobs -o ${INSTALL_DIR}/pkgs -r "^container-hysds_lightweight-jobs-v2"

  # Check if we downloaded part files and reassemble
  if ls ${INSTALL_DIR}/pkgs/container-hysds_lightweight-jobs-*.part-* 1> /dev/null 2>&1; then
    echo "Reassembling chunked package..."
    cd ${INSTALL_DIR}/pkgs
    base_file=$(ls container-hysds_lightweight-jobs-*.part-aa | sed 's/\.part-aa$//')
    cat ${base_file}.part-* > ${base_file}
    rm ${base_file}.part-*
  fi

  ${BASE_PATH}/download_latest.py $API_URL hysds hysds-dockerfiles -o ${INSTALL_DIR}/pkgs -r "^docker-registry"
  ${BASE_PATH}/download_latest.py $API_URL hysds hysds-dockerfiles -o ${INSTALL_DIR}/pkgs -r "^logstash-"

  # build hysds_ui
  install_hysds_ui $OPS hysds_ui
fi
