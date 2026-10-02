docker run -d \
  --name jellyfin \
  --net=host \
  -v ~/jellyfin/config:/config \
  -v ~/jellyfin/cache:/cache \
  -v /home/carlos/jellyfin/music:/media/music \
  --restart unless-stopped \
  jellyfin/jellyfin
