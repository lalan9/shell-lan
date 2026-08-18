#!/bin/bash
# ============================================
# NodeH 服务自动重启安装脚本 (无交互开机自启版)
# 兼容 Debian 11 (Bullseye) 和 12 (Bookworm)
# 目标服务: xboard-node.service
# ============================================

set -e

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # 无色

# 服务名称
SERVICE_NAME="xboard-node.service"

# 日志函数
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

# 检查是否以 root 运行
check_root() {
    if [[ $EUID -ne 0 ]]; then
        log_error "此脚本必须以 root 用户运行！"
        log_info "请使用: sudo $0"
        exit 1
    fi
}

# 检查 Debian 版本
check_debian_version() {
    if [[ -f /etc/debian_version ]]; then
        DEBIAN_VERSION=$(cat /etc/debian_version | cut -d. -f1)
        log_info "检测到 Debian 版本: $DEBIAN_VERSION"
        
        if [[ $DEBIAN_VERSION -ge 11 ]]; then
            log_success "Debian 版本兼容 (11/12)"
        else
            log_warning "此脚本针对 Debian 11/12 优化，但继续执行..."
        fi
    else
        log_warning "不是 Debian 系统，但继续执行..."
    fi
}

# 检查 xboard-node.service 是否存在
check_nodeh_service() {
    log_info "正在检查 $SERVICE_NAME 是否存在..."
    
    if systemctl list-units --full -all | grep -q "$SERVICE_NAME"; then
        log_success "找到 $SERVICE_NAME"
        
        # 显示服务状态
        echo -e "\n${BLUE}当前服务状态:${NC}"
        systemctl status "$SERVICE_NAME" --no-pager -l | head -10
        echo
        return 0
    else
        log_warning "未找到 $SERVICE_NAME！但将继续安装定时器配置..."
        return 1
    fi
}

# 创建重启脚本
create_restart_script() {
    log_info "正在创建重启脚本..."
    
    cat > /usr/local/bin/restart-nodeh.sh << 'EOF'
#!/bin/bash
# ============================================
# NodeH 服务重启脚本
# 由 setup-node-restart.sh 生成
# 目标服务: xboard-node.service
# ============================================

SERVICE_NAME="xboard-node.service"
LOG_FILE="/var/log/nodeh-restart.log"
MAX_LOG_SIZE=10485760  # 10MB

# 日志轮转函数
rotate_log() {
    if [[ -f "$LOG_FILE" ]] && [[ $(stat -c%s "$LOG_FILE") -gt $MAX_LOG_SIZE ]]; then
        mv "$LOG_FILE" "${LOG_FILE}.old"
        touch "$LOG_FILE"
        echo "$(date '+%Y-%m-%d %H:%M:%S'): 日志已轮转" >> "$LOG_FILE"
    fi
}

# 记录日志函数
log_message() {
    echo "$(date '+%Y-%m-%d %H:%M:%S'): $1" >> "$LOG_FILE"
}

# 检查服务状态
check_service() {
    if systemctl is-active --quiet "$SERVICE_NAME"; then
        return 0
    else
        return 1
    fi
}

# 主执行逻辑
main() {
    # 日志轮转
    rotate_log
    
    # 记录重启前的状态
    if check_service; then
        log_message "服务正在运行，准备重启..."
    else
        log_message "服务未运行，准备启动..."
    fi
    
    # 执行重启
    if systemctl restart "$SERVICE_NAME" 2>&1 | tee -a "$LOG_FILE"; then
        log_message "服务重启成功"
        
        # 验证重启是否成功
        sleep 2
        if check_service; then
            log_message "服务现在正常运行"
        else
            log_message "警告: 服务重启后未能正常启动"
        fi
    else
        log_message "错误: 服务重启失败"
        exit 1
    fi
}

# 执行主函数
main
EOF

    chmod +x /usr/local/bin/restart-nodeh.sh
    log_success "重启脚本已创建: /usr/local/bin/restart-nodeh.sh"
}

# 创建日志文件并设置权限
setup_log_file() {
    log_info "正在设置日志文件..."
    
    touch /var/log/nodeh-restart.log
    chmod 644 /var/log/nodeh-restart.log
    log_success "日志文件已创建: /var/log/nodeh-restart.log"
}

# 配置 systemd 定时器与开机自启
setup_systemd_timer() {
    log_info "正在配置 Systemd 定时器与开机自启..."

    # 1. 确保 xboard-node.service 本身已开启开机自启
    if systemctl list-units --full -all | grep -q "$SERVICE_NAME"; then
        systemctl enable "$SERVICE_NAME" 2>/dev/null || true
        log_success "已将 $SERVICE_NAME 设置为开机自启"
    fi

    # 2. 创建用于执行重启脚本的 service 文件
    cat > /etc/systemd/system/nodeh-restart.service << 'EOF'
[Unit]
Description=重启 xboard-node.service
After=network.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/restart-nodeh.sh
User=root
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

    # 3. 创建 timer 文件
    cat > /etc/systemd/system/nodeh-restart.timer << 'EOF'
[Unit]
Description=每小时重启 xboard-node.service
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

    # 重载 systemd 配置
    systemctl daemon-reload

    # 4. 设置定时器开机自启并立即启动
    systemctl enable nodeh-restart.timer
    systemctl start nodeh-restart.timer

    log_success "Systemd 定时器配置完成并已设置开机自启"
    log_info "定时器当前状态:"
    systemctl status nodeh-restart.timer --no-pager
}

# 主函数
main() {
    clear
    echo "=========================================="
    echo "  NodeH 服务自动重启安装脚本 (Systemd 模式)"
    echo "  兼容 Debian 11/12"
    echo "  目标服务: xboard-node.service"
    echo "=========================================="
    echo
    
    # 检查权限
    check_root
    
    # 检查系统
    check_debian_version
    
    # 检查 xboard-node.service
    check_nodeh_service
    
    # 创建脚本和日志
    create_restart_script
    setup_log_file
    
    # 直接执行 Systemd 定时器配置
    setup_systemd_timer
    
    echo
    log_success "安装已全部自动完成！"
    log_info "日志文件位置: /var/log/nodeh-restart.log"
    log_info "手动测试重启: /usr/local/bin/restart-nodeh.sh"
    echo
    log_info "定时器管理常用命令:"
    echo "  - 查看下次执行时间: systemctl list-timers nodeh-restart.timer"
    echo "  - 停止定时重启:     systemctl stop nodeh-restart.timer"
    echo "  - 禁用开机自启定时器: systemctl disable nodeh-restart.timer"
}

# 执行主函数
main "$@"
