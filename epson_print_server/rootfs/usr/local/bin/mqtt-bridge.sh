#!/usr/bin/with-contenv bashio
# Printer state -> Home Assistant (MQTT discovery), and buttons -> CUPS.
# Uses the MQTT broker Home Assistant provides (Mosquitto add-on).

# bashio turns on errexit/pipefail/nounset; this loop expects "failing" commands
# (grep -c with no match, lpstat with no jobs), so switch them off.
set +o errexit +o pipefail +o nounset

PRINTER="$(bashio::config 'printer_name')"
INFO="$(bashio::config 'printer_info')"
VERSION="$(bashio::app.version 2>/dev/null || bashio::addon.version)"

if ! bashio::services.available "mqtt"; then
    bashio::log.info "MQTT is not available: printer sensors in Home Assistant are off"
    exec sleep infinity
fi

MQTT_HOST="$(bashio::services mqtt 'host')"
MQTT_PORT="$(bashio::services mqtt 'port')"
MQTT_USER="$(bashio::services mqtt 'username')"
MQTT_PASS="$(bashio::services mqtt 'password')"

# for the finish script (publishes "offline")
umask 077
printf 'MQTT_HOST=%q\nMQTT_PORT=%q\nMQTT_USER=%q\nMQTT_PASS=%q\n' \
    "${MQTT_HOST}" "${MQTT_PORT}" "${MQTT_USER}" "${MQTT_PASS}" > /run/mqtt.env

BASE="epson_print_server"
NODE="epson_l3101"
DISCOVERY="homeassistant"
STATE_FILE="/data/jobs.json"

mqtt_pub() {
    mosquitto_pub -h "${MQTT_HOST}" -p "${MQTT_PORT}" -u "${MQTT_USER}" -P "${MQTT_PASS}" \
        -i "${NODE}_pub_$$" "$@"
}

# ---------- discovery ----------
DEVICE="$(jq -nc --arg name "${INFO}" --arg sw "${VERSION}" \
    '{identifiers:["epson_print_server"], name:$name, manufacturer:"Epson",
      model:"L3101 (USB, CUPS)", sw_version:$sw,
      configuration_url:"http://homeassistant.local:631/printers/'"${PRINTER}"'"}')"

discover() { # component object_id json-without-device
    local component="$1" object="$2" body="$3"
    local payload
    payload="$(jq -nc --argjson b "${body}" --argjson d "${DEVICE}" \
        --arg uid "${NODE}_${object}" --arg ent "${component}.${NODE}_${object}" \
        --arg avail "${BASE}/availability" \
        '$b + {unique_id:$uid, default_entity_id:$ent, device:$d,
               availability_topic:$avail}')"
    mqtt_pub -r -t "${DISCOVERY}/${component}/${NODE}/${object}/config" -m "${payload}"
}

S="${BASE}/state"
discover sensor status '{"name":"Стан","state_topic":"'"${S}"'","value_template":"{{ value_json.status }}","icon":"mdi:printer"}'
discover sensor message '{"name":"Повідомлення","state_topic":"'"${S}"'","value_template":"{{ value_json.message }}","icon":"mdi:message-alert-outline"}'
discover binary_sensor usb '{"name":"Підключення USB","state_topic":"'"${S}"'","value_template":"{{ value_json.usb }}","device_class":"connectivity"}'
discover binary_sensor problem '{"name":"Проблема","state_topic":"'"${S}"'","value_template":"{{ value_json.problem }}","device_class":"problem"}'
discover sensor queue '{"name":"Черга","state_topic":"'"${S}"'","value_template":"{{ value_json.queue }}","unit_of_measurement":"завд.","state_class":"measurement","icon":"mdi:tray-full"}'
discover sensor jobs_total '{"name":"Надруковано завдань","state_topic":"'"${S}"'","value_template":"{{ value_json.jobs_total }}","state_class":"total_increasing","icon":"mdi:counter"}'
discover sensor last_job '{"name":"Останнє завдання","state_topic":"'"${S}"'","value_template":"{{ value_json.last_job_result }}","json_attributes_topic":"'"${BASE}"'/last_job","icon":"mdi:file-document-check-outline"}'
discover sensor last_job_time '{"name":"Час останнього завдання","state_topic":"'"${S}"'","value_template":"{{ value_json.last_job_time if value_json.last_job_time else None }}","device_class":"timestamp"}'
discover button resume '{"name":"Відновити принтер","command_topic":"'"${BASE}"'/cmd","payload_press":"resume","icon":"mdi:play-circle-outline"}'
discover button cancel_all '{"name":"Скасувати всі завдання","command_topic":"'"${BASE}"'/cmd","payload_press":"cancel_all","icon":"mdi:cancel"}'

mqtt_pub -r -t "${BASE}/availability" -m "online"
bashio::log.info "Printer sensors published to Home Assistant via MQTT"

# ---------- buttons ----------
(
    while true; do
        mosquitto_sub -h "${MQTT_HOST}" -p "${MQTT_PORT}" -u "${MQTT_USER}" -P "${MQTT_PASS}" \
            -i "${NODE}_cmd" -t "${BASE}/cmd" 2>/dev/null |
        while read -r cmd; do
            case "${cmd}" in
                resume)
                    bashio::log.info "Button: resume printer"
                    cupsenable "${PRINTER}"; cupsaccept "${PRINTER}" ;;
                cancel_all)
                    bashio::log.info "Button: cancel all jobs"
                    cancel -a "${PRINTER}" ;;
            esac
        done
        sleep 5
    done
) &

# ---------- state loop ----------
[ -f "${STATE_FILE}" ] || echo '{"last_id":0,"total":0,"last":{}}' > "${STATE_FILE}"
LAST_ID="$(jq -r '.last_id // 0' "${STATE_FILE}")"
TOTAL="$(jq -r '.total // 0' "${STATE_FILE}")"
LAST_RESULT="$(jq -r '.last.result // "—"' "${STATE_FILE}")"
LAST_TIME="$(jq -r '.last.time // ""' "${STATE_FILE}")"
PREV=""

result_text() {
    case "$1" in
        *completed-successfully*) echo "Надруковано" ;;
        *canceled*|*cancelled*) echo "Скасовано" ;;
        *aborted*|*stopped*|*error*) echo "Помилка" ;;
        *) echo "Завершено" ;;
    esac
}

while true; do
    # printer state
    LINES="$(lpstat -p "${PRINTER}" 2>/dev/null)"
    FIRST="$(printf '%s\n' "${LINES}" | head -n1)"
    MESSAGE="$(printf '%s\n' "${LINES}" | sed -n '2p' | sed 's/^[[:space:]]*//')"
    if [ -z "${FIRST}" ]; then
        STATUS="Невідомо"
    elif printf '%s' "${FIRST}" | grep -q "disabled"; then
        STATUS="Зупинений"
    elif printf '%s' "${FIRST}" | grep -q "now printing"; then
        STATUS="Друкує"
    else
        STATUS="Готовий"
    fi
    [ -n "${MESSAGE}" ] || MESSAGE="—"

    # USB: an Epson device (vendor 04b8) is plugged in
    if grep -qs "^04b8$" /sys/bus/usb/devices/*/idVendor; then USB="ON"; else USB="OFF"; fi

    PROBLEM="OFF"
    if [ "${STATUS}" = "Зупинений" ] || [ "${USB}" = "OFF" ] || [ "${MESSAGE}" != "—" ]; then PROBLEM="ON"; fi

    QUEUE="$(lpstat -o "${PRINTER}" 2>/dev/null | grep -c "^${PRINTER}-")"

    # finished jobs: count new ones, remember the newest
    DONE="$(lpstat -W completed -l -o "${PRINTER}" 2>/dev/null)"
    MAX_ID="$(printf '%s\n' "${DONE}" | sed -n "s/^${PRINTER}-\([0-9]\+\).*/\1/p" | sort -n | tail -n1)"
    MAX_ID="${MAX_ID:-0}"
    if [ "${MAX_ID}" -lt "${LAST_ID}" ]; then LAST_ID=0; fi   # CUPS restarted, ids start over
    if [ "${MAX_ID}" -gt "${LAST_ID}" ]; then
        NEW="$(printf '%s\n' "${DONE}" | sed -n "s/^${PRINTER}-\([0-9]\+\).*/\1/p" | awk -v l="${LAST_ID}" '$1>l' | wc -l)"
        BLOCK="$(printf '%s\n' "${DONE}" | awk -v id="${PRINTER}-${MAX_ID}" '
            index($0, id" ")==1 || $1==id {on=1; print; next}
            on && /^[^[:space:]]/ {on=0}
            on {print}')"
        USER_NAME="$(printf '%s\n' "${BLOCK}" | head -n1 | awk '{print $2}')"
        ALERTS="$(printf '%s\n' "${BLOCK}" | sed -n 's/^[[:space:]]*Alerts:[[:space:]]*//p' | head -n1)"
        LAST_RESULT="$(result_text "${ALERTS}")"
        LAST_TIME="$(date -Iseconds)"
        TOTAL=$((TOTAL + NEW))
        LAST_ID="${MAX_ID}"
        jq -nc --argjson id "${LAST_ID}" --argjson total "${TOTAL}" \
            --arg result "${LAST_RESULT}" --arg time "${LAST_TIME}" --arg user "${USER_NAME}" \
            --arg alerts "${ALERTS}" --arg job "${PRINTER}-${MAX_ID}" \
            '{last_id:$id, total:$total, last:{job:$job, result:$result, time:$time, user:$user, reasons:$alerts}}' \
            > "${STATE_FILE}"
        mqtt_pub -r -t "${BASE}/last_job" -m "$(jq -c '.last' "${STATE_FILE}")"
    fi

    STATE="$(jq -nc --arg status "${STATUS}" --arg message "${MESSAGE}" --arg usb "${USB}" \
        --arg problem "${PROBLEM}" --argjson queue "${QUEUE:-0}" --argjson jobs_total "${TOTAL}" \
        --arg last_job_result "${LAST_RESULT}" --arg last_job_time "${LAST_TIME}" \
        '{status:$status, message:$message, usb:$usb, problem:$problem, queue:$queue,
          jobs_total:$jobs_total, last_job_result:$last_job_result, last_job_time:$last_job_time}')"
    if [ "${STATE}" != "${PREV}" ]; then
        mqtt_pub -r -t "${S}" -m "${STATE}" && PREV="${STATE}"
    fi
    sleep 10
done
