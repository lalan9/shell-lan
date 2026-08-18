#!/bin/bash
# ============================================
# NodeH 服务自动重启安装脚本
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
        log_warning "未找到 $SERVICE_NAME！"
        read -p "是否继续安装？(y/n): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            log_error "退出安装..."
            exit 1
        fi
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

# 方案一：使用 systemd timer（推荐）
setup_systemd_timer() {
    log_info "正在配置 systemd 定时器（推荐方案）..."

    # 创建 service 文件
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

    # 创建 timer 文件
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

    # 重载 systemd
    systemctl daemon-reload

    # 启用并启动 timer
    systemctl enable nodeh-restart.timer
    systemctl start nodeh-restart.timer

    log_success "Systemd 定时器已创建并启动"
    log_info "定时器状态:"
    systemctl status nodeh-restart.timer --no-pager
}

# 方案二：使用 cron（备选）
setup_cron() {
    log_info "正在配置 cron 定时任务（备选方案）..."

    # 检查 cron 是否安装
    if ! command -v crontab &> /dev/null; then
        log_info "正在安装 cron..."
        apt-get update -qq
        apt-get install -y cron
    fi

    # 添加 cron 任务
    CRON_JOB="0 * * * * /usr/local/bin/restart-nodeh.sh > /dev/null 2>&1"
    
    # 检查是否已存在
    if crontab -l 2>/dev/null | grep -q "restart-nodeh.sh"; then
        log_warning "cron 任务已存在，正在移除旧条目..."
        crontab -l 2>/dev/null | grep -v "restart-nodeh.sh" | crontab -
    fi

    # 添加新任务
    (crontab -l 2>/dev/null; echo "$CRON_JOB") | crontab -

    # 重启 cron
    systemctl restart cron
    systemctl enable cron

    log_success "cron 任务已添加: $CRON_JOB"
}

# 选择安装方式
choose_installation() {
    echo
    log_info "请选择安装方式:"
    echo "  1) Systemd 定时器（Debian 11/12 推荐）"
    echo "  2) Cron 定时任务（传统方式）"
    echo "  3) 两者都安装（定时器为主）"
    echo "  4) 取消安装"
    read -p "请输入选择 [1-4]: " choice

    case $choice in
        1)
            setup_systemd_timer
            ;;
        2)
            setup_cron
            ;;
        3)
            setup_systemd_timer
            setup_cron
            log_warning "两种方式都已安装。Systemd 定时器将作为主要方式。"
            ;;
        4)
            log_info "安装已取消。"
            exit 0
            ;;
        *)
            log_error "无效的选择"
            exit 1
            ;;
    esac
}

# 卸载功能
uninstall() {
    log_warning "此操作将移除所有 xboard-node.service 的自动重启配置！"
    read -p "确定要继续吗？(y/n): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        log_info "正在移除 systemd 定时器..."
        systemctl stop nodeh-restart.timer 2>/dev/null || true
        systemctl disable nodeh-restart.timer 2>/dev/null || true
        rm -f /etc/systemd/system/nodeh-restart.timer
        rm -f /etc/systemd/system/nodeh-restart.service
        
        log_info "正在移除 cron 任务..."
        crontab -l 2>/dev/null | grep -v "restart-nodeh.sh" | crontab - 2>/dev/null || true
        
        log_info "正在移除脚本和日志..."
        rm -f /usr/local/bin/restart-nodeh.sh
        rm -f /var/log/nodeh-restart.log
        
        log_info "正在重新加载 systemd..."
        systemctl daemon-reload
        
        log_success "卸载完成！"
    else
        log_info "卸载已取消。"
    fi
}

# 显示状态
show_status() {
    log_info "=== NodeH 自动重启状态 ==="
    
    echo -e "\n${BLUE}目标服务:${NC}"
    if systemctl list-units --full -all | grep -q "xboard-node.service"; then
        echo "  服务名: xboard-node.service"
        echo "  状态: $(systemctl is-active xboard-node.service 2>/dev/null || echo '未知')"
    else
        echo "  服务名: xboard-node.service（未找到）"
    fi
    
    echo -e "\n${BLUE}Systemd 定时器:${NC}"
    if systemctl is-active --quiet nodeh-restart.timer 2>/dev/null; then
        echo "  状态: $(systemctl is-active nodeh-restart.timer)"
        echo "  下次执行: $(systemctl list-timers nodeh-restart.timer --no-pager | grep -v 'NEXT' | awk '{print $1, $2}')"
    else
        echo "  状态: 未安装或未激活"
    fi
    
    echo -e "\n${BLUE}Cron 定时任务:${NC}"
    if crontab -l 2>/dev/null | grep -q "restart-nodeh.sh"; then
        echo "  状态: 已安装"
        echo "  任务:"
        crontab -l 2>/dev/null | grep "restart-nodeh.sh" | sed 's/^/    /'
    else
        echo "  状态: 未安装"
    fi
    
    echo -e "\n${BLUE}最近的日志记录:${NC}"
    if [[ -f /var/log/nodeh-restart.log ]]; then
        tail -5 /var/log/nodeh-restart.log | sed 's/^/  /'
    else
        echo "  未找到日志文件"
    fi
}

# 手动测试
test_restart() {
    log_info "正在测试 xboard-node.service 重启脚本..."
    
    if systemctl list-units --full -all | grep -q "xboard-node.service"; then
        log_info "当前服务状态:"
        systemctl status xboard-node.service --no-pager -l | head -5
        
        log_info "正在执行重启脚本..."
        /usr/local/bin/restart-nodeh.sh
        
        log_success "测试完成"
        log_info "新的服务状态:"
        systemctl status xboard-node.service --no-pager -l | head -5
    else
        log_error "未找到 xboard-node.service，无法测试"
    fi
}

# 查看日志
view_logs() {
    if [[ -f /var/log/nodeh-restart.log ]]; then
        log_info "正在显示实时日志（按 Ctrl+C 退出）..."
        echo "=========================================="
        tail -f /var/log/nodeh-restart.log
    else
        log_error "日志文件不存在"
    fi
}

# 主函数
main() {
    clear
    echo "=========================================="
    echo "  NodeH 服务自动重启安装脚本"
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
    
    # 显示菜单
    echo
    log_info "请选择操作:"
    echo "  1) 安装自动重启"
    echo "  2) 查看状态"
    echo "  3) 卸载"
    echo "  4) 测试重启脚本"
    echo "  5) 查看日志"
    echo "  6) 退出"
    read -p "请输入选择 [1-6]: " action
    
    case $action in
        1)
            choose_installation
            show_status
            ;;
        2)
            show_status
            ;;
        3)
            uninstall
            ;;
        4)
            test_restart
            ;;
        5)
            view_logs
            ;;
        6)
            log_info "退出程序..."
            exit 0
            ;;
        *)
            log_error "无效的选择"
            exit 1
            ;;
    esac
    
    echo
    log_success "操作完成！"
    log_info "日志文件位置: /var/log/nodeh-restart.log"
    log_info "手动重启命令: /usr/local/bin/restart-nodeh.sh"
    echo
    log_info "定时器管理命令:"
    echo "  - 启动: systemctl start nodeh-restart.timer"
    echo "  - 停止: systemctl stop nodeh-restart.timer"
    echo "  - 状态: systemctl status nodeh-restart.timer"
    echo "  - 禁用: systemctl disable nodeh-restart.timer"
}

# 执行主函数
main "$@"
