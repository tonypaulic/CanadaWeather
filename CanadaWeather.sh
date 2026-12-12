#!/bin/sh
#
# Genmon weather script to fetch Canadian weather data from weather.gc.ca
# Requires: xfce4-genmon-plugin curl
# POSIX sh; works on Linux (GNU) and BSD systems

# --- Settings --------------------------------------------------------

CITY="Whitby, Ontario"
LAT="43.898"
LON="-78.939"
MOONPHASE_REF_DATE="Jan 21 2023"
MOONPHASE_REF_PERCENT=0

# --- Support Functions -----------------------------------------------

# literal tab and newline for building the tooltip
TAB=$(printf '\t')
NL='
'

# a straight line separator
LINE=$(printf '<u>%140s</u>' "")

# detect OS type for platform-specific commands
detect_os() {
    case "$(uname -s)" in
        Linux*)                            echo "linux" ;;
        FreeBSD*|OpenBSD*|NetBSD*|Darwin*) echo "bsd" ;;
        *)                                 echo "unknown" ;;
    esac
}
OS_TYPE=$(detect_os)

# float comparison: fcmp "1.5 < 2" returns 0 (true) or 1 (false)
fcmp() {
    awk "BEGIN { exit !($1) }" </dev/null 2>/dev/null
}

# print the first substring on stdin matching an ERE (insteead of grep -o | head -n 1)
first_match() {
    RE=$1 awk 'match($0, ENVIRON["RE"]) { print substr($0, RSTART, RLENGTH); exit }'
}

# convert "7:29 am" / "4:41 PM" to "07:29" / "16:41"
to_24h() {
    printf '%s\n' "$1" | awk '{
        split($1, t, ":");
        h = t[1] + 0; m = t[2] + 0;
        ampm = tolower($2);
        if (ampm == "pm" && h != 12) h += 12;
        if (ampm == "am" && h == 12) h = 0;
        printf "%02d:%02d\n", h, m;
    }'
}

# platform-specific date command wrapper for parsing dates
parse_date_to_epoch() {
    if [ "$OS_TYPE" = "linux" ]; then
        date --date "$1" +%s 2>/dev/null
    else
        date -j -f "%b %d %Y" "$1" +%s 2>/dev/null || \
        date -j -f "%Y-%m-%d %H:%M" "$1" +%s 2>/dev/null || \
        date -j -f "%H:%M" "$1" +%s 2>/dev/null
    fi
}

# platform-specific date command for formatting time
format_time() {
    if [ "$OS_TYPE" = "linux" ]; then
        date -d "$1 today" +"%-l:%M %P" 2>/dev/null
    else
        date -j -f "%H:%M" "$1" "+%l:%M %p" 2>/dev/null | sed 's/^ *//'
    fi
}

# function to convert Environment Canada icon code to weather icon name
convert_to_linux_icon() {
    case $1 in
        00|01|30|31)  # Clear/Sunny
            if [ "$2" = "true" ]; then echo "weather-clear-night"; else echo "weather-clear"; fi ;;
        02|03|04|32|33|34)  # Partly cloudy / A mix of sun and cloud
            if [ "$2" = "true" ]; then echo "weather-few-clouds-night"; else echo "weather-few-clouds"; fi ;;
        10)  # Cloudy
            echo "weather-overcast" ;;
        05|06|28)  # Mainly cloudy / Increasing cloud
            echo "weather-clouds" ;;
        08|12|13|39)  # Rain / Drizzle / Showers
            echo "weather-showers" ;;
        09)  # Thunderstorms
            echo "weather-storm" ;;
        15|16|17|18|26|27)  # Snow / Flurries / Ice pellets
            echo "weather-snow" ;;
        07|11|14|19|20|21)  # Freezing rain / Rain and snow / Rain showers or flurries
            echo "weather-showers-scattered" ;;
        22|23|24|25|44|45|46|47|48)  # Haze / Smoke / Fog
            echo "weather-fog" ;;
        40|43)  # Windy, blowing
            echo "weather-windy" ;;
        *)  # Default
            echo "weather-severe-alert" ;;
    esac
}

# function to determine if it's nighttime based on sunrise/sunset
is_nighttime() {
    _now=$(date +%s)
    _rise=$(to_24h "$1")
    _set=$(to_24h "$2")

    if [ "$OS_TYPE" = "linux" ]; then
        _today=$(date +%Y-%m-%d)
        _rise_s=$(date -d "$_today $_rise" +%s 2>/dev/null)
        _set_s=$(date -d "$_today $_set" +%s 2>/dev/null)
    else
        _today=$(date +%Y%m%d)
        _rise_s=$(date -j -f "%Y%m%d%H:%M" "${_today}${_rise}" +%s 2>/dev/null)
        _set_s=$(date -j -f "%Y%m%d%H:%M" "${_today}${_set}" +%s 2>/dev/null)
    fi

    # if conversion failed, fall back to simple hour check
    if [ -z "$_rise_s" ] || [ -z "$_set_s" ]; then
        _hour=$(date +%H)
        if [ "$_hour" -ge 20 ] || [ "$_hour" -lt 6 ]; then echo "true"; else echo "false"; fi
        return
    fi

    if [ "$_now" -lt "$_rise_s" ] || [ "$_now" -gt "$_set_s" ]; then
        echo "true"
    else
        echo "false"
    fi
}

# function to calculate humidex using Environment Canada formula
# H = T + 0.5555 * (e - 10), e = vapour pressure in hPa
calculate_humidex() {
    awk -v t="$1" -v d="$2" 'BEGIN {
        e = 6.11 * exp(5417.7530 * ((1 / 273.16) - (1 / (273.15 + d))));
        printf "%.1f\n", t + 0.5555 * (e - 10.0);
    }'
}

# wind chill Oct-Mar, humidex Apr-Sep
is_winter_month() {
    case $(date +%m) in
        10|11|12|01|02|03) echo "true" ;;
        *)                 echo "false" ;;
    esac
}

# function to determine "Feels Like" temperature based on season
get_feels_like() {
    _final=$1
    if [ "$(is_winter_month)" = "true" ]; then
        [ -n "$2" ] && _final=$2
    else
        if [ -n "$3" ] && fcmp "$3 > $1 + 1"; then
            _final=$3
        fi
    fi

    # standard rounding (0.5 rounds away from zero), +0 avoids "-0"
    _rounded=$(awk -v f="$_final" 'BEGIN { print int(f + (f >= 0 ? 0.5 : -0.5)) + 0 }')

    # pango colour coding based on float limits
    if fcmp "$_final < -14.5"; then
        echo "<span foreground='#ADD8E6'>$_rounded °C</span>"  # light blue (cold)
    elif fcmp "$_final > 29.5"; then
        echo "<span foreground='#FF0000'>$_rounded °C</span>"  # red (hot)
    else
        echo "$_rounded °C"
    fi
}

# function to calculate moon phase (0-99, percent through synodic month)
calculate_moon_phase() {
    _ref=$(parse_date_to_epoch "$MOONPHASE_REF_DATE")
    [ -z "$_ref" ] && return
    _now=$(date +%s)
    _centi=$(( 100 * (_now - _ref) / 2551443 ))
    echo $(( (_centi + MOONPHASE_REF_PERCENT) % 100 ))
}

# function to convert moon phase percent to descriptive text
get_moon_phase_name() {
    _pct=$1
    if [ "$_pct" -lt 50 ]; then
        _illum=$(( _pct * 2 ))
    else
        _illum=$(( (100 - _pct) * 2 ))
    fi

    # thresholds are the 6.25% boundaries rounded up to integers
    if   [ "$_pct" -lt 7 ];  then _name="🌑  New Moon";        _col="#333333"
    elif [ "$_pct" -lt 19 ]; then _name="🌒  Waxing Crescent"; _col="#666666"
    elif [ "$_pct" -lt 32 ]; then _name="🌓  First Quarter";   _col="#999999"
    elif [ "$_pct" -lt 44 ]; then _name="🌔  Waxing Gibbous";  _col="#cccccc"
    elif [ "$_pct" -lt 57 ]; then _name="🌕  Full Moon";       _col="#ffffff"
    elif [ "$_pct" -lt 69 ]; then _name="🌖  Waning Gibbous";  _col="#cccccc"
    elif [ "$_pct" -lt 82 ]; then _name="🌗  Last Quarter";    _col="#999999"
    elif [ "$_pct" -lt 94 ]; then _name="🌘  Waning Crescent"; _col="#666666"
    else                          _name="🌑  New Moon";        _col="#333333"
    fi

    printf '%s   <small><span foreground="%s">( %s%% illumination )</span></small>\n' \
        "$_name" "$_col" "$_illum"
}

# fetch a URL to stdout using whatever client is available
http_get() {
    if command -v curl >/dev/null 2>&1; then      # if curl exists, use it
        curl -s "$1"
    elif command -v fetch >/dev/null 2>&1; then   # FreeBSD base
        fetch -qo - "$1"
    elif command -v wget >/dev/null 2>&1; then    # Linux, BusyBox
        wget -qO - "$1"
    elif command -v ftp >/dev/null 2>&1; then     # OpenBSD / NetBSD base
        ftp -V -o - "$1" 2>/dev/null
    else
        echo "http_get: no HTTP client found" >&2
        return 1
    fi
}

# --- Get the data ---------------------------------------------------

# fetch each source once
XML_URL="https://weather.gc.ca/rss/weather/${LAT}_${LON}_e.xml"
WEB_URL="https://weather.gc.ca/en/location/index.html?coords=${LAT},${LON}"
PAGE_HTML=$(http_get "$WEB_URL")
FORECAST_XML=$(http_get "$XML_URL")

# sunrise and sunset (needed for nighttime detection)
RAW_SUNRISE=$(printf '%s\n' "$PAGE_HTML" | \
    first_match 'Sunrise:</dt><dd[^>]*>[0-9]+:[0-9]+' | sed 's/.*>//')
RAW_SUNSET=$(printf '%s\n' "$PAGE_HTML" | \
    first_match 'Sunset:</dt><dd[^>]*>[0-9]+:[0-9]+' | sed 's/.*>//')
SUNRISE=$(format_time "$RAW_SUNRISE")
SUNSET=$(format_time "$RAW_SUNSET")

# moon phase
MOON_PCT=$(calculate_moon_phase)
if [ -n "$MOON_PCT" ]; then
    MOON_PHASE=$(get_moon_phase_name "$MOON_PCT")
else
    MOON_PHASE=""
fi

# get the active watches and warnings, colour code the output strings
WATCHES_ALERTS_TITLE=$(printf '%s\n' "$FORECAST_XML" | awk -F'[<>]' '
/entry/ {
    getline;
    if (match($3, /YELLOW|ORANGE|RED/)) {
        color_name = substr($3, RSTART, RLENGTH);
        if (color_name == "RED") hex = "#FF0000";
        else if (color_name == "ORANGE") hex = "#FFA500";
        else if (color_name == "YELLOW") hex = "#FFFF00";

        split($3, a, ",");
        text_out = a[1];
        gsub(color_name, "", text_out);
        gsub(/^[ \t]+|[ \t]+$/, "", text_out);

        printf "<span foreground=\"%s\">%s</span>\n", hex, text_out;
    }
}')

# extract the Current Conditions entry
CURRENT_CONDITIONS=$(printf '%s\n' "$FORECAST_XML" | \
  awk '/<entry>/ {flag=1; entry=""}
       flag {entry=entry $0 "\n"}
       /<\/entry>/ && flag {
         if (entry ~ /Current Conditions/) print entry;
         flag=0
       }')

# extract the summary
SUMMARY=$(printf '%s\n' "$CURRENT_CONDITIONS" | \
  tr '\n' ' ' | \
  sed 's/.*<!\[CDATA\[\(.*\)\]\]>.*/\1/')

# extract one field from the summary: get_field "Label" [suffix-to-strip]
get_field() {
    printf '%s\n' "$SUMMARY" | \
      sed -n "s/.*<b>$1:<\/b>[[:space:]]*\([^<]*\)$2<br\/>.*/\1/p" | \
      sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

OBSERVED_AT=$(get_field "Observed at")
CONDITION=$(get_field "Condition")
TEMPERATURE=$(get_field "Temperature" "\&deg;C")
VISIBILITY=$(get_field "Visibility")
HUMIDITY=$(get_field "Humidity")
WIND_CHILL=$(get_field "Wind Chill")
DEWPOINT=$(get_field "Dewpoint" "\&deg;C")
WIND=$(get_field "Wind")
AIR_QUALITY=$(get_field "Air Quality Health Index")

PRESSURE=$(printf '%s\n' "$SUMMARY" | \
  sed -n 's/.*<b>Pressure\( \/ Tendency\)\{0,1\}:<\/b> \([^<]*\)<br\/>.*/\2/p' | \
  sed 's/^[[:space:]]*//;s/[[:space:]]*$//')

TEMPERATURE_ROUNDED=$(awk -v t="$TEMPERATURE" \
  'BEGIN { print int(t + (t >= 0 ? 0.5 : -0.5)) + 0 }')

# get air quality text and colour code output
case $AIR_QUALITY in
    0|1|2|3)  AIR_QUALITY_TEXT="Low Risk" ;;
    4|5|6)    AIR_QUALITY_TEXT="<span foreground=\"yellow\">Moderate Risk</span>" ;;
    7|8|9|10) AIR_QUALITY_TEXT="<span foreground=\"pink\">High Risk</span>" ;;
    *)        AIR_QUALITY_TEXT="" ;;
esac

# calculate humidex
if [ -n "$TEMPERATURE" ] && [ -n "$DEWPOINT" ]; then
    HUMIDEX=$(calculate_humidex "$TEMPERATURE" "$DEWPOINT")
else
    HUMIDEX=""
fi

# calculate "Feels Like" temperature based on season
FEELS_LIKE=$(get_feels_like "$TEMPERATURE" "$WIND_CHILL" "$HUMIDEX")

# extract the weather icon code from the already-fetched page
WEATHER_ICON=$(printf '%s\n' "$PAGE_HTML" | \
  first_match '/weathericons/[0-9]+\.gif' | \
  sed 's|.*/||; s|\.gif$||')

# convert to icon name using actual sunrise/sunset times
NIGHT_CHECK=$(is_nighttime "$SUNRISE" "$SUNSET")
LINUX_ICON=$(convert_to_linux_icon "$WEATHER_ICON" "$NIGHT_CHECK")

# extract all forecast titles and summaries
ALL_FORECASTS=$(printf '%s\n' "$FORECAST_XML" | tr -d '\n' | \
    sed 's/<entry>/\
<entry>/g' | \
    sed -n 's/.*<title>\([^:]*:\).*<summary[^>]*>\(.*\)<\/summary>.*/<b>\1<\/b> <small>\2/p' | \
    sed 's/&lt;br\/&gt;/ /g' | \
    sed 's/Forecast issued.*$//g' | \
    sed 's/[[:space:]]*$/<\/small>/')

# find the line where "Current Conditions" appears; start after it (fallback: line 3)
cc_line=$(printf '%s\n' "$ALL_FORECASTS" | grep -n "Current Conditions" | head -n 1 | cut -d: -f1)
if [ -n "$cc_line" ]; then
    line_num=$((cc_line + 1))
else
    line_num=3
fi

# collect the next 5 forecasts, separated by a blank line
DAY_FORECASTS=""
count=0
while [ "$count" -lt 5 ] && [ "$line_num" -le 20 ]; do
    forecast=$(printf '%s\n' "$ALL_FORECASTS" | sed -n "${line_num}p")
    if [ -n "$DAY_FORECASTS" ]; then
        DAY_FORECASTS="${DAY_FORECASTS}${NL}${NL}"
    fi
    DAY_FORECASTS="${DAY_FORECASTS}${forecast}"
    count=$((count + 1))
    line_num=$((line_num + 1))
done

# build the tooltip (may need to adjust the number of ${TAB}s to fit font)
TOOLTIP="<big><b>${CITY}:${TAB}  ${TEMPERATURE} °C and ${CONDITION}</b></big>

Feels Like:${TAB}${FEELS_LIKE}

Air Quality:${TAB}${AIR_QUALITY}   <small>( ${AIR_QUALITY_TEXT} )</small>
Humidity:${TAB}${TAB}${HUMIDITY}
Pressure:${TAB}${TAB}${PRESSURE}
Visibility:${TAB}${TAB}${VISIBILITY}
Wind:${TAB}${TAB}${WIND}

Sunrise:${TAB}${TAB}${SUNRISE}
Sunset:${TAB}${TAB}${SUNSET}

Moon Phase:${TAB}${MOON_PHASE}
${LINE}

${DAY_FORECASTS}
${LINE}
"

if [ -n "$WATCHES_ALERTS_TITLE" ]; then
    TOOLTIP="${TOOLTIP}
<i>${WATCHES_ALERTS_TITLE}
</i>"
fi

TOOLTIP="${TOOLTIP}
<small><i>Observed at: ${OBSERVED_AT}
Source: Environment and Climate Change Canada (weather.gc.ca)</i></small>"

# --- Show it --------------------------------------------------------

printf '<icon>%s</icon>' "$LINUX_ICON"
printf '<iconclick>%s</iconclick>' "exo-open $WEB_URL"
printf '<txt>%s</txt>' "${TEMPERATURE_ROUNDED} °C  "
printf '<tool>%s</tool>' "$TOOLTIP"
printf '<css>%s</css>' ".genmon_imagebutton image {-gtk-icon-transform: scale(1.4);}"

exit 0