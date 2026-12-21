#!/usr/bin/env bash
# Установка на чистую Ubuntu 22.04/24.04: sudo bash install.sh
set -e
apt update && apt install -y dnsmasq nginx samba git dotnet-sdk-8.0
mkdir -p /opt/pxe-deploy /srv/tftp /srv/www
cp -r . /opt/pxe-deploy && cd /opt/pxe-deploy
test -f wwwroot/index.html
dotnet publish -c Release -o publish
cp dnsmasq.conf /etc/dnsmasq.d/pxe.conf
cp nginx-pxe.conf /etc/nginx/sites-available/pxe && ln -sf /etc/nginx/sites-available/pxe /etc/nginx/sites-enabled/pxe
rm -f /etc/nginx/sites-enabled/default
cp -r autoinstall /srv/www/
cp pxe-backend.service /etc/systemd/system/
systemctl daemon-reload && systemctl enable --now pxe-backend dnsmasq nginx
echo "Готово. Положите undionly.kpxe и ipxe.efi в /srv/tftp, wimboot и WinPE в /srv/www."