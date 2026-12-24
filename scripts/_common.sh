#!/bin/bash

#=================================================
# COMMON VARIABLES
#=================================================

conf_dir="$install_dir/config"

#=================================================
# PERSONAL HELPERS
#=================================================

init_settings() {
    ynh_app_setting_set_default --key=jwt_secret --value="$(ynh_string_random --length=32)"
    ynh_app_setting_set_default --key=secure_link_secret --value="$(ynh_string_random)"
    ynh_app_setting_set_default --key=autoassembly_enable --value="true"
        if [[ "$autoassembly_enable" == "0" ]]; then
            autoassembly_enable=false
        elif [[ "$autoassembly_enable" == "1" ]]; then
            autoassembly_enable=true
        fi
    autoassembly_enable=${autoassembly_enable,,}
    ynh_app_setting_set_default --key=autoassembly_step --value="1m"
    ynh_app_setting_set_default --key=autoassembly_interval --value="3m"

    # ynh_add_config doesn't transform 0 into false and 1 into true...
    ynh_app_setting_set_default --key=reject_unauthorized --value="true"
    if [[ "$reject_unauthorized" == "0" ]]; then
        reject_unauthorized=false
    elif [[ "$reject_unauthorized" == "1" ]]; then
        reject_unauthorized=true
    fi
    reject_unauthorized=${reject_unauthorized,,}
    # if official_build was set previously, invert the value
    official_build=${official_build:-0}
    ynh_app_setting_set_default --key=rebuild_without_limitations --value="$((1-official_build))" # true
    
    ynh_app_setting_set_default --key=phone_edition --value="true"
    
    # Renew cache tag
    cache_tag=$(date +'%Y.%m.%d-%H%M' | openssl md5 | awk '{print $2}')
    ynh_app_setting_set --app="$app" --key=cache_tag --value="$cache_tag"
}

set_permissions() {
    chown -R "$app:$app" "$install_dir"
    chown "$app:www-data" "$install_dir"
    chown "$app:www-data" "$install_dir/documentserver"
    chmod go=--- "$install_dir/"{bin,config,Data}
    if [ -d "$install_dir/src" ] ; then
        chmod go=--- "$install_dir/src"
    fi

    chmod o=--- "$install_dir/documentserver"
    chmod a-w "$install_dir/documentserver"
    if [ -f "$install_dir/config/local.json" ] ; then
        chmod 400 "$install_dir/config/local.json"
    fi
}

setup_sources() {
    mkdir -p "$install_dir/Data"
    mkdir -p "/var/log/$app/"
    ynh_hide_info ynh_safe_rm "$install_dir/deb"
    ynh_hide_info ynh_safe_rm "$install_dir/src"
    ynh_hide_info ynh_safe_rm "$install_dir/bin"
    ynh_hide_info ynh_safe_rm "$install_dir/documentserver"
    ynh_hide_info ynh_safe_rm "$conf_dir"
    mkdir -p "$conf_dir"
    ynh_setup_source --dest_dir="$install_dir/deb"
    pushd "$install_dir/deb"
    ar vx "$install_dir/deb/onlyoffice-documentserver.deb"

    # We use the .deb cause tar.xz doesn't contains submodules and management scripts
    tar xf "$install_dir/deb/data.tar.xz"
    popd
    mv "$install_dir/deb/etc/onlyoffice/documentserver/default.json" "$conf_dir/default.json"
    mv "$install_dir/deb/etc/onlyoffice/documentserver/production-linux.json" "$conf_dir/production-linux.json"
    mv "$install_dir/deb/etc/onlyoffice/documentserver/log4js" "$conf_dir/log4js"
    mv "$install_dir/deb/etc/onlyoffice/documentserver/nginx" "$conf_dir/nginx"
    mv "$install_dir/deb/var/www/onlyoffice/documentserver" "$install_dir/documentserver"
    mv "$install_dir/deb/usr/bin" "$install_dir/bin"
    mkdir -p "$install_dir/documentserver/fonts"
    ynh_safe_rm "$install_dir/deb"

        # Activate smartphone editor
    if [[ "$phone_edition" == "1" ]]; then
    sed -i 's/isSupportEditFeature=()=>!1/isSupportEditFeature=()=>!0/g' $install_dir/documentserver/web-apps/apps/*/mobile/dist/js/app.js
    fi

    set_permissions

    #ynh_setup_source --source_id="fonts" --dest_dir="/usr/share/fonts/custom/" 

    # Some config an scripts should be patched in order to support 
    # ynh files and port organisation
    ynh_replace --match="/var/www/onlyoffice/" --replace="$install_dir/" --file="$conf_dir/production-linux.json"
    ynh_replace --match="/etc/onlyoffice/documentserver/" --replace="$install_dir/config/" --file="$conf_dir/production-linux.json"
    ynh_replace --match="/var/lib/onlyoffice/documentserver/App_Data/" --replace="$data_dir/" --file="$conf_dir/production-linux.json"
    ynh_store_file_checksum "$conf_dir/production-linux.json"

    # Hack for documentserver script
    for script in $(find "$install_dir/bin/" -type f)
    do
        ynh_replace --match="/var/www/onlyoffice/" --replace="$install_dir/" --file="$script"
        ynh_replace --match="/etc/onlyoffice/documentserver" --replace="$conf_dir" --file="$script"
        ynh_replace --match="ds:ds" --replace="$app:$app" --file="$script"
        ynh_replace --match="ds-docservice" --replace="$app" --file="$script"
        ynh_replace --match="ds-converter" --replace="$app" --file="$script"
    done
    ynh_replace --match="localhost:8000" --replace="localhost:$port" --file="$install_dir/bin/documentserver-prepare4shutdown.sh"

    ynh_replace --match=".*/etc/nginx/includes/ds-cache.conf.*" --replace='sed "/set $cache_tag /s/.*/set \$cache_tag \"$HASH\";/" /etc/nginx/conf.d/'$domain'.d/'$app'.conf' --file="$install_dir/bin/documentserver-flush-cache"
    ynh_replace --match="documentserver-flush-cache" --replace="$install_dir/bin/documentserver-flush-cache" --file="$install_dir/bin/documentserver-generate-allfonts"
    ynh_replace --match="documentserver-static-gzip" --replace="$install_dir/bin/documentserver-static-gzip" --file="$install_dir/bin/documentserver-generate-allfonts"
    # ynh_hide_info ynh_safe_rm "$conf_dir/nginx/ds.conf"
    ln -sfn /etc/nginx/conf.d/$domain.d/$app.conf "$conf_dir/nginx/ds.conf"
    # ynh_hide_info "$conf_dir/nginx/includes/ds-docservice.conf"
    ln -sfn /etc/nginx/conf.d/$domain.d/$app.conf "$conf_dir/nginx/includes/ds-docservice.conf"

}

compile() {
    pushd "$install_dir"
    ynh_hide_warnings npm install @yao-pkg/pkg
    popd
    pushd "$install_dir/src"
    ynh_hide_warnings npm ci
    ynh_hide_warnings npm run build

    ynh_hide_warnings ../node_modules/.bin/pkg DocService --options max_old_space_size=4096 -o $install_dir/documentserver/server/DocService/docservice
    ynh_hide_warnings ../node_modules/.bin/pkg FileConverter -o $install_dir/documentserver/server/FileConverter/converter
    ynh_hide_warnings ../node_modules/.bin/pkg Metrics -o $install_dir/documentserver/server/Metrics/metrics
    popd

    # Activate smartphone editor
    sed -i 's/isSupportEditFeature=()=>!1/isSupportEditFeature=()=>!0/g' $install_dir/documentserver/web-apps/apps/*/mobile/dist/js/app.js
    
    # Avoid taking up space unnecessarily
    ynh_hide_info "$install_dir/src"
}

add_services_in_ynh() {
    systemctl enable "$app.service" --quiet
    yunohost service add "$app" --description="$app" --log="/var/log/$app/$app.log"
}

apply_system_config() {
    # Create a dedicated NGINX config using the conf/nginx.conf template
    ynh_config_add_nginx

    # Create a dedicated systemd config
    ynh_config_add_systemd --service="$app" --template=docservice.service
    add_services_in_ynh
    chown -R "$app:$app" "/var/log/$app/"

    # Use logrotate to manage application logfile(s)
    ynh_config_add_logrotate

    # This is not in official setup but it could help to avoid overload and lost data
    # It runs a restart which triggers document-prepare4shutdown.sh script (in ExecStop) so all documents are force saved and all clients disconnected.
    # Note: may be the autoAssembly config is enough, and that's not necessary anymore.
    ynh_config_add --template="cron" --destination="/etc/cron.d/$app"
 
}

##############################
### upgrade from 9.4.0
##############################
ynh_rabbitmq_remove_vhost() {
    rabbitmqctl delete_user "$rabbitmq_user"
    rabbitmqctl delete_vhost "$rabbitmq_vhost"
}

ynh_remove_old_services() {
    for service in "$app-converter" "$app-docservice" "$app-metrics" "$app"; do
        if ynh_hide_warnings yunohost service status "$service" >/dev/null; then
            yunohost service remove "$service"
        fi
        ynh_config_remove_systemd "$service"
    done
}

ynh_purge_old_versions() {
    # if dpkg --compare-versions "$YNH_CURRENT_VERSION" le "10.0.1~ynh1"; then
     if ynh_app_upgrading_from_version_before 10.0.0~ynh1; then
        ynh_rabbitmq_remove_vhost
        ynh_remove_old_services
        ynh_safe_rm "/var/log/$app/metrics"
        ynh_safe_rm "/var/log/$app/docservice"
        ynh_safe_rm "/var/log/$app/converter"
    fi
}

##############################
##############################

configure_redis() {
    redis_db=$(ynh_app_setting_get --app="$app" --key=redis_db)
    if [[ "$redis_db" == "" ]]; then
        redis_db=$(ynh_redis_get_free_db)
        ynh_app_setting_set --app="$app" --key=redis_db --value="$redis_db"
    fi
}

#=================================================
# EXPERIMENTAL HELPERS
#=================================================


ynh_hide_info() {
    OLD_YNH_STDINFO=$YNH_STDINFO
    YNH_STDINFO=/dev/null
    # Note that "$@" is used and not $@, c.f. https://unix.stackexchange.com/a/129077
    "$@"
    YNH_STDINFO=$OLD_YNH_STDINFO
}
