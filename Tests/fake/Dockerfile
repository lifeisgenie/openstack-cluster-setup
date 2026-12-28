# 테스트용 가짜 물리 서버. 실제 OpenStack 없이 SSH 로그인부터 생성/삭제까지 확인한다.
FROM python:3.12-slim
RUN apt-get update -qq && apt-get install -y -qq openssh-server openssl >/dev/null && mkdir -p /run/sshd \
 && pip install -q python-openstackclient \
 && mv /usr/local/bin/openstack /usr/local/bin/openstack-real
RUN echo 'root:test-only' | chpasswd \
 && printf 'PermitRootLogin yes\nPasswordAuthentication yes\n' > /etc/ssh/sshd_config.d/00-test.conf \
 && echo 'export PATH=/usr/local/bin:$PATH; echo "welcome banner"' > /root/.bash_profile \
 && printf 'export OS_AUTH_URL=http://fake:5000/v3\nexport OS_PROJECT_NAME=admin\n' > /root/contrabass-openrc
COPY openstack /usr/local/bin/openstack
RUN chmod +x /usr/local/bin/openstack
CMD ["/usr/sbin/sshd", "-D", "-e"]
