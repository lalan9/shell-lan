#!/bin/bash
# ============================================
# NodeH 内存/CPU检测自动重启安装脚本
# Debian 11 / Debian 12
#
# 每小时检测一次
# 内存 >90% 或 CPU >85% 自动重启 xboard-node.service
# 指标正常不重启
# ============================================

set -e


# 颜色
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'


SERVICE_NAME="xboard-node.service"



log_info() {
    echo -e "${BLUE}[信息]${NC} $1"
}


log_success() {
    echo -e "${GREEN}[成功]${NC} $1"
}


log_warning() {
    echo -e "${YELLOW}[警告]${NC} $1"
}


log_error() {
    echo -e "${RED}[错误]${NC} $1"
}



# 检查root

check_root() {

    if [[ $EUID -ne 0 ]]; then

        log_error "必须使用root运行"

        exit 1

    fi

}



# Debian检测

check_debian_version() {


    if [[ -f /etc/debian_version ]]; then


        VERSION=$(cat /etc/debian_version | cut -d. -f1)


        log_info "Debian版本: $VERSION"


        if [[ $VERSION -ge 11 ]]; then

            log_success "系统兼容"

        fi


    fi

}




# 检查服务

check_nodeh_service() {


    log_info "检查 $SERVICE_NAME"


    if systemctl list-unit-files | grep -q "$SERVICE_NAME"; then


        log_success "找到 $SERVICE_NAME"


        systemctl status "$SERVICE_NAME" \
        --no-pager -l | head -10


    else


        log_warning "未找到服务，继续安装"


    fi

}




# 创建检测脚本

create_restart_script() {


cat > /usr/local/bin/restart-nodeh.sh << 'EOF'

#!/bin/bash


SERVICE_NAME="xboard-node.service"

LOG_FILE="/var/log/nodeh-restart.log"

MAX_LOG_SIZE=10485760


# 日志轮转

rotate_log(){

    if [[ -f "$LOG_FILE" ]] && \
    [[ $(stat -c%s "$LOG_FILE") -gt $MAX_LOG_SIZE ]]; then

        mv "$LOG_FILE" "${LOG_FILE}.old"

        touch "$LOG_FILE"

    fi

}




log_message(){

    echo "$(date '+%Y-%m-%d %H:%M:%S'): $1" >> "$LOG_FILE"

}




check_service(){

    systemctl is-active --quiet "$SERVICE_NAME"

}




# 获取内存百分比

get_memory_usage(){


    free | awk '/Mem:/{

        printf("%.0f",($3/$2)*100)

    }'


}




# 获取CPU使用率（1秒采样）

get_cpu_usage(){

    vmstat 1 2 | awk 'NR==4 {printf("%.0f", 100-$15)}'

}




main(){


    rotate_log



    MEMORY_USAGE=$(get_memory_usage)

    CPU_USAGE=$(get_cpu_usage)



    log_message "当前内存使用率: ${MEMORY_USAGE}% | CPU使用率: ${CPU_USAGE}%"



    # 内存和CPU都正常

    if [ "$MEMORY_USAGE" -le 90 ] && [ "$CPU_USAGE" -le 85 ]; then



        log_message "内存<=90% 且 CPU<=85%，不执行重启"



        # 服务异常自动恢复

        if ! check_service; then


            log_message "检测到服务停止，尝试启动"


            systemctl start "$SERVICE_NAME"


            sleep 3


            if check_service; then

                log_message "服务启动成功"

            else

                log_message "服务启动失败"

            fi


        fi



        exit 0


    fi




    # 任一指标超标

    if [ "$MEMORY_USAGE" -gt 90 ]; then

        log_message "内存超过90%，触发处理"

    fi

    if [ "$CPU_USAGE" -gt 85 ]; then

        log_message "CPU超过85%，触发处理"

    fi



    if check_service; then



        log_message "执行重启 $SERVICE_NAME"



        if systemctl restart "$SERVICE_NAME"; then



            sleep 3



            if check_service; then


                log_message "服务重启成功"


            else


                log_message "服务重启后异常"


            fi



        else


            log_message "服务重启失败"


        fi



    else



        log_message "服务停止，执行启动"



        systemctl start "$SERVICE_NAME"



        sleep 3



        if check_service; then


            log_message "服务启动成功"


        else


            log_message "服务启动失败"


        fi



    fi



}



main

EOF



chmod +x /usr/local/bin/restart-nodeh.sh


log_success "检测脚本创建完成"

}




# 日志

setup_log(){


touch /var/log/nodeh-restart.log

chmod 644 /var/log/nodeh-restart.log


}




# systemd

setup_systemd(){



systemctl enable "$SERVICE_NAME" 2>/dev/null || true




cat > /etc/systemd/system/nodeh-restart.service << EOF

[Unit]

Description=检测xboard-node内存和CPU


After=network.target



[Service]

Type=oneshot

ExecStart=/usr/local/bin/restart-nodeh.sh

User=root

StandardOutput=journal

StandardError=journal

EOF






cat > /etc/systemd/system/nodeh-restart.timer << EOF


[Unit]

Description=每小时检测xboard-node内存和CPU并按条件重启


Requires=nodeh-restart.service




[Timer]

OnCalendar=hourly

OnBootSec=5min

OnUnitActiveSec=1h

Persistent=true

RandomizedDelaySec=30




[Install]

WantedBy=timers.target


EOF





systemctl daemon-reload



systemctl enable nodeh-restart.timer



systemctl restart nodeh-restart.timer



log_success "定时检测已启动"



}




main(){


clear


echo "=========================================="

echo " NodeH 内存/CPU检测自动重启"

echo " xboard-node.service"

echo "=========================================="


check_root


check_debian_version


check_nodeh_service


create_restart_script


setup_log


setup_systemd



echo

log_success "安装完成"

echo

echo "查看日志:"
echo "tail -f /var/log/nodeh-restart.log"

echo

echo "查看定时器:"
echo "systemctl list-timers nodeh-restart.timer"


}



main "$@"
