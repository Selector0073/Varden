# З'єднання з клієнтом

import arbiter_updater
import common
import conf
import failure_reporter
import mailer
import metric
import nginx
import systemd

#* list of functions that the client should have access to

# arbiter_updater
is_need_update()
update()

# common
get_processes()
add_process()
remove_process()

# conf
add_conf()
read_conf()
update_conf()

# systemd
create_systemd()
read_systemd()
update_systemd()
delete_systemd()
run_systemctl()
reload_systemd()
reenable_systemd()
restart_systemd()
disable_systemd()
enable_systemd()
view_logs_systemd()
view_status_systemd()

# nginx
create_nginx()
read_nginx()
update_nginx()
delete_nginx()
test_nginx()
reload_nginx()
restart_nginx()
start_nginx()
stop_nginx()
enable_site()
disable_site()
is_site_enabled()
view_logs()
view_status()

# metric
get_data()
