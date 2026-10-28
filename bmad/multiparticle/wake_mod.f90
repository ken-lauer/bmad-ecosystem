module wake_mod

use multipole_mod
use random_mod


! Particles per chunk in sr_longitudinal_wake_bunch / sr_transverse_wake_bunch (bounds their scratch memory).
integer, parameter, private :: sr_wake_chunk = 65536

contains

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine randomize_lr_wake_frequencies (ele, set_done)
! 
! Routine to randomize the frequencies of the lr wake HOMs according to:
!   freq = freq_in * (1 + lr_freq_spread) * rr)
! where rr is a Gaussian distributed random number with unit variance.
!
! Input:
!   ele -- ele_struct: Element with wake. If no wake then nothing is done.
!      %value(freq_in$)        -- Frequency.
!
! Output:
!   ele      -- ele_struct: Element with wake frequencies set.
!     %wake%lr%mode(:)%freq -- Set frequency.
!   set_done -- Logical, optional: Set True if there where lr wakes to be set.
!                 False otherwise.
!-

subroutine randomize_lr_wake_frequencies (ele, set_done)

implicit none

type (ele_struct), target :: ele
type (wake_lr_struct), pointer :: lr
logical, optional :: set_done
integer n
real(rp) rr

!

lr => ele%wake%lr
if (present(set_done)) set_done = .false.
if (lr%freq_spread == 0 .or. .not. associated(ele%wake)) return

do n = 1, size(lr%mode)
  call ran_gauss (rr)
  if (lr%mode(n)%freq_in < 0) cycle
  lr%mode(n)%freq = lr%mode(n)%freq_in * (1 + lr%freq_spread * rr)
  if (present(set_done)) set_done = .true.
enddo

end subroutine randomize_lr_wake_frequencies

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine zero_lr_wakes_in_lat (lat)
!
! Routine to zero the long range wake amplitudes for the elements that have
! long range wakes in a lattice.
!
! Input:
!   lat -- Lat_struct: Lattice
!
! Output:
!   lat -- Lat_struct: Lattice
!     %ele(:) -- Lattice elements
!       %wake%lr%mode(:)%b_sin -> Set to zero
!       %wake%lr%mode(:)%b_cos -> Set to zero
!       %wake%lr%mode(:)%a_sin -> Set to zero
!       %wake%lr%mode(:)%a_cos -> Set to zero
!-       

subroutine zero_lr_wakes_in_lat (lat)

implicit none

type (lat_struct) lat
integer i

!

do i = 1, lat%n_ele_max
  if (.not. associated(lat%ele(i)%wake)) cycle
  lat%ele(i)%wake%lr%mode%b_sin = 0; lat%ele(i)%wake%lr%mode%b_cos = 0
  lat%ele(i)%wake%lr%mode%a_sin = 0; lat%ele(i)%wake%lr%mode%a_cos = 0
  lat%ele(i)%wake%lr%t_ref = 0
enddo

end subroutine zero_lr_wakes_in_lat

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine track1_lr_wake (bunch, ele)
!
! Subroutine to put in the long-range wakes for particle tracking.
!
! Input:
!   ele         -- ele_struct: Element with wakes.
!   bunch       -- bunch_struct: Bunch to track.
!
! Output:
!   ele         -- Ele_struct: Element with updated wake amplitudes.
!   bunch       -- bunch_struct: Kicked bunch.
!+

subroutine track1_lr_wake (bunch, ele)

implicit none

type (bunch_struct), target :: bunch
type (ele_struct) ele
type (coord_struct), pointer :: particle
type (wake_lr_mode_struct), pointer :: mode

real(rp) t0, dt, dt_phase, kx0, ky0, ff0, w_norm, w_skew
real(rp) omega, f_damp, f_exp, ff, c_dt, s_dt, kx, ky, vec(6)
real(rp) c_a, s_a, kxx, exp_shift, a_sin, b_sin, t_cut
real(rp) da_sin, da_cos, db_sin, db_cos

integer n_mode, i, j, k, i0, n

character(*), parameter :: r_name = 'track1_lr_wake'

! Check to see if we need to do any calc

if (.not. bmad_com%lr_wakes_on) return
if (.not. associated(ele%wake)) return
if (bunch%n_live == 0) return

if (.not. associated(ele%wake)) return
if (ele%wake%lr%amp_scale == 0) return

!

n_mode = size(ele%wake%lr%mode)
if (n_mode == 0) return  

! To prevent floating point overflow, the %a and %b factors are shifted 
! to be with respect to lr%t_ref which is the wake reference time.

i0 = bunch%ix_z(1)
t0 = bunch%particle(i0)%t   ! Time of particle at head of bunch.

do i = 1, size(ele%wake%lr%mode)
  mode => ele%wake%lr%mode(i)

  omega = twopi * mode%freq
  f_damp = mode%damp
  dt = ele%wake%lr%time_scale * (t0 - ele%wake%lr%t_ref)
  exp_shift = exp(-dt * f_damp)

  mode%b_sin = exp_shift * mode%b_sin
  mode%b_cos = exp_shift * mode%b_cos
  mode%a_sin = exp_shift * mode%a_sin
  mode%a_cos = exp_shift * mode%a_cos

  ! Need to shift a_sin, etc, since particle z is with respect to the bunch center.
  if (mode%freq_in >= 0) then  ! If not fundamental mode
    c_dt = cos (dt * omega)
    s_dt = sin (dt * omega)
    b_sin = mode%b_sin
    mode%b_sin =  c_dt * b_sin + s_dt * mode%b_cos
    mode%b_cos = -s_dt * b_sin + c_dt * mode%b_cos
    a_sin = mode%a_sin
    mode%a_sin =  c_dt * a_sin + s_dt * mode%a_cos
    mode%a_cos = -s_dt * a_sin + c_dt * mode%a_cos
  endif
enddo

ele%wake%lr%t_ref = t0

! Loop over all modes: kick particles and update wakes.

do i = 1, size(ele%wake%lr%mode)

  mode => ele%wake%lr%mode(i)

  omega = twopi * mode%freq
  f_damp = mode%damp

  if (mode%polarized) then
    c_a = cos(twopi*mode%angle)
    s_a = sin(twopi*mode%angle)
  endif

  !

  da_sin = 0; da_cos = 0; db_sin = 0; db_cos = 0

  do k = 1, size(bunch%particle)
    particle => bunch%particle(bunch%ix_z(k))
    if (particle%state /= alive$) cycle
    ff0 = ele%wake%lr%amp_scale * abs(particle%charge) * mode%r_over_q

    dt = ele%wake%lr%time_scale * (particle%t - ele%wake%lr%t_ref)
    f_exp = dt * f_damp
    if (abs(f_exp) > 100) then
      call out_io(s_error$, r_name, 'LR wake damping factor times the bunch width is large enough to cause floating point overflow.', &
                                    'For element: ' // ele_full_name(ele) // ', Mode # ' // int_str(i) // ', damping factor: ' // real_str(f_damp), &
                                    'All particles will be marked as lost.')
      bunch%particle%state = lost$
      return
    endif

    dt_phase = dt
    if (mode%freq_in < 0 .and. .not. bmad_com%absolute_time_tracking) then
      dt_phase = dt_phase + ele%value(phi0_multipass$) / omega ! Fundamental mode phase shift
    endif

    ! The spatial variation of the normal and skew
    ! components is the same as the spatial variation of a multipole kick.

    call ab_multipole_kick (0.0_rp, 1.0_rp, mode%m, particle%species, +1, particle, kx0, ky0)

    ! longitudinal self-wake

    if (ele%wake%lr%self_wake_on) then
      ff = ff0 * omega / (2 * particle%p0c)

      kx = ff * kx0
      ky = ff * ky0

      if (mode%polarized) then
        w_norm = -(kx * c_a * c_a + ky * s_a * c_a)
        w_skew = -(kx * c_a * s_a + ky * s_a * s_a)
      else
        w_norm = -kx
        w_skew = -ky
      endif

      particle%vec(6) = particle%vec(6) + (w_norm * kx0 + w_skew * ky0) * cos(twopi * mode%phi)
    endif

    ! Longitudinal non-self-wake kick

    ff = exp(-f_exp) / particle%p0c
    c_dt = cos (dt_phase * omega + twopi * mode%phi)
    s_dt = sin (dt_phase * omega + twopi * mode%phi)

    w_norm = (mode%b_sin * ff * (-f_damp * s_dt + omega * c_dt) + mode%b_cos * ff * (f_damp * c_dt + omega * s_dt)) / c_light
    w_skew = (mode%a_sin * ff * (-f_damp * s_dt + omega * c_dt) + mode%a_cos * ff * (f_damp * c_dt + omega * s_dt)) / c_light

    particle%vec(6) = particle%vec(6) + w_norm * kx0 + w_skew * ky0

    ! Transverse wake kick (Note: Transverse has no self-wake kick)

    if (mode%m /= 0) then
      w_norm = ff * (-mode%b_sin * s_dt + mode%b_cos * c_dt)
      w_skew = ff * (-mode%a_sin * s_dt + mode%a_cos * c_dt)

      call ab_multipole_kick (w_skew, w_norm, mode%m-1, particle%species, +1, particle, kx, ky)

      particle%vec(2) = particle%vec(2) + mode%m * kx
      particle%vec(4) = particle%vec(4) + mode%m * ky
    endif

    ! Update wake amplitudes

    ff = ff0 * c_light * exp(f_exp) 

    if (mode%polarized) then
      kx = ff * (kx0 * c_a * c_a + ky0 * s_a * c_a)
      ky = ff * (kx0 * c_a * s_a + ky0 * s_a * s_a)
    else
      kx = ff * kx0 
      ky = ff * ky0
    endif

    db_sin = db_sin - kx * cos(dt_phase * omega)
    db_cos = db_cos - kx * sin(dt_phase * omega)
    da_sin = da_sin - ky * cos(dt_phase * omega)
    da_cos = da_cos - ky * sin(dt_phase * omega)

  enddo  ! Particles

  ! Add to wake mode.

  mode%b_sin = mode%b_sin + db_sin
  mode%b_cos = mode%b_cos + db_cos
  mode%a_sin = mode%a_sin + da_sin
  mode%a_cos = mode%a_cos + da_cos

enddo  ! Wake modes

end subroutine track1_lr_wake

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine sr_longitudinal_wake_particle (ele, orbit)
!
! Routine to apply the short-range wake longitudinal component kick to a particle and then add 
! to the existing longitudinal wake the contribution from the particle.
!
! Input:
!   ele     -- Ele_struct: Element with wakes.
!   orbit   -- Coord_struct: Particle coords.
!
! Output:
!   ele     -- Ele_struct: Element with wakes.
!   orbit   -- Coord_struct: coords after the kick.
!+

subroutine sr_longitudinal_wake_particle (ele, orbit)

type (ele_struct), target :: ele
type (wake_sr_mode_struct), pointer :: mode
type (coord_struct) orbit

integer i
real(rp) arg, f0, ff, c, s, dz, exp_factor, w_norm

!

if (ele%wake%sr%amp_scale == 0) return
dz = ele%wake%sr%z_scale * (orbit%vec(5) - ele%wake%sr%z_ref_long) ! Should be negative
ele%wake%sr%z_ref_long = orbit%vec(5)

f0 = ele%wake%sr%amp_scale * abs(orbit%charge) / orbit%p0c
if (ele%wake%sr%scale_with_length) f0 = f0 * ele%value(l$) 

! Loop over wakes

do i = 1, size(ele%wake%sr%long)

  mode => ele%wake%sr%long(i)
  ff = f0 * mode%amp

  ! Kick particle from existing wake

  exp_factor = exp(dz * mode%damp)

  arg = ele%wake%sr%z_scale * orbit%vec(5) * mode%k
  c = cos (arg)
  s = sin (arg)
  w_norm = mode%b_sin * exp_factor * s + mode%b_cos * exp_factor * c

  select case (mode%position_dependence)
  case (none$, x_leading$, y_leading$)
    orbit%vec(6) = orbit%vec(6) - w_norm
  case (x_trailing$)
    orbit%vec(6) = orbit%vec(6) - w_norm * orbit%vec(1)
  case (y_trailing$)
    orbit%vec(6) = orbit%vec(6) - w_norm * orbit%vec(3)
  end select

  ! Self kick

  select case (mode%position_dependence)
  case (none$)
    orbit%vec(6) = orbit%vec(6) - ff * sin(twopi * mode%phi) / 2
  case (x_leading$, x_trailing$)
    orbit%vec(6) = orbit%vec(6) - orbit%vec(1) * ff * sin(twopi * mode%phi) / 2
  case (y_leading$, y_trailing$)
    orbit%vec(6) = orbit%vec(6) - orbit%vec(3) * ff * sin(twopi * mode%phi) / 2
  end select

  ! Add to wake

  arg = twopi * mode%phi - ele%wake%sr%z_scale * orbit%vec(5) * mode%k
  c = cos (arg)
  s = sin (arg)

  ! The monopole wake does not have any skew components.

  select case (mode%position_dependence)
  case (none$, x_trailing$, y_trailing$)
    mode%b_sin = mode%b_sin * exp_factor + ff * c
    mode%b_cos = mode%b_cos * exp_factor + ff * s
  case (x_leading$)
    mode%b_sin = mode%b_sin * exp_factor + orbit%vec(1) * ff * c
    mode%b_cos = mode%b_cos * exp_factor + orbit%vec(1) * ff * s
  case (y_leading$)
    mode%b_sin = mode%b_sin * exp_factor + orbit%vec(3) * ff * c
    mode%b_cos = mode%b_cos * exp_factor + orbit%vec(3) * ff * s
  end select

enddo

end subroutine sr_longitudinal_wake_particle

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine sr_longitudinal_wake_arr (ele, ix_z, n_live, z, x, y, charge, p0c, pz)
!
! Same as calling sr_longitudinal_wake_particle for particles ix_z(1:n_live) in order. The wake sums are a
! sequential recurrence over the particles, but the recurrence only depends on each particle's z, x, y and
! charge, which the kicks do not change. So for each chunk of particles:
!   1. (parallel) the particle data and the exponential/trigonometric factors are gathered,
!   2. (serial)   the recurrence is evaluated on these contiguous arrays, saving each particle's wake,
!   3. (parallel) the kicks are applied.
! The same expressions are evaluated in the same order as in sr_longitudinal_wake_particle.
!
! Input:
!   ele         -- ele_struct: Element with wakes.
!   ix_z(:)     -- integer: Particle order from order_in_z.
!   n_live      -- integer: Number of live particles.
!   z(:), x(:), y(:), charge(:), p0c(:) -- real(rp): Particle coordinates, charges and reference momenta.
!
! Output:
!   ele         -- ele_struct: Mode wake sums and %wake%sr%z_ref_long updated.
!   pz(:)       -- real(rp): Kicked.
!-

subroutine sr_longitudinal_wake_arr (ele, ix_z, n_live, z, x, y, charge, p0c, pz)

type (ele_struct), target :: ele
type (wake_sr_mode_struct), pointer :: mode

real(rp), pointer, intent(in) :: z(:), x(:), y(:), charge(:), p0c(:), pz(:)
integer ix_z(:)

real(rp), allocatable :: ef(:,:), cs(:,:,:), pd(:,:), w(:,:)
real(rp) arg, f0, ff, dz, z_prev, b_sin, b_cos
integer n_live, i, j, jj, k, nm, j0, j1, nc

!

if (ele%wake%sr%amp_scale == 0) return
nm = size(ele%wake%sr%long)
if (n_live == 0) return

nc = min(n_live, sr_wake_chunk)
allocate (ef(nm, nc), cs(4, nm, nc), pd(5, nc), w(nm, nc))

do j0 = 1, n_live, sr_wake_chunk
  j1 = min(j0 + sr_wake_chunk - 1, n_live)

  ! Gather: pd = (z, x, y, |charge|, p0c) and the per-mode factors.

  !$OMP parallel do private(jj, k, z_prev, dz, i, arg) if (j1 - j0 > 10000)
  do j = j0, j1
    jj = j - j0 + 1
    k = ix_z(j)
    if (j == 1) then
      z_prev = ele%wake%sr%z_ref_long
    else
      z_prev = z(ix_z(j-1))
    endif
    pd(:, jj) = [z(k), x(k), y(k), abs(charge(k)), p0c(k)]
    dz = ele%wake%sr%z_scale * (z(k) - z_prev) ! Should be negative
    do i = 1, nm
      ef(i, jj) = exp(dz * ele%wake%sr%long(i)%damp)
      arg = ele%wake%sr%z_scale * z(k) * ele%wake%sr%long(i)%k
      cs(1, i, jj) = cos (arg)
      cs(2, i, jj) = sin (arg)
      arg = twopi * ele%wake%sr%long(i)%phi - ele%wake%sr%z_scale * z(k) * ele%wake%sr%long(i)%k
      cs(3, i, jj) = cos (arg)
      cs(4, i, jj) = sin (arg)
    enddo
  enddo
  !$OMP end parallel do

  ! Recurrence.

  ! The modes are independent: one mode at a time, its sums held in locals.

  ele%wake%sr%z_ref_long = pd(1, j1 - j0 + 1)
  do i = 1, nm
    mode => ele%wake%sr%long(i)
    b_sin = mode%b_sin;  b_cos = mode%b_cos
    do jj = 1, j1 - j0 + 1
      f0 = ele%wake%sr%amp_scale * pd(4, jj) / pd(5, jj)
      if (ele%wake%sr%scale_with_length) f0 = f0 * ele%value(l$) 
      ff = f0 * mode%amp
      w(i, jj) = b_sin * ef(i, jj) * cs(2, i, jj) + b_cos * ef(i, jj) * cs(1, i, jj)

      ! Add to wake. The monopole wake does not have any skew components.

      select case (mode%position_dependence)
      case (none$, x_trailing$, y_trailing$)
        b_sin = b_sin * ef(i, jj) + ff * cs(3, i, jj)
        b_cos = b_cos * ef(i, jj) + ff * cs(4, i, jj)
      case (x_leading$)
        b_sin = b_sin * ef(i, jj) + pd(2, jj) * ff * cs(3, i, jj)
        b_cos = b_cos * ef(i, jj) + pd(2, jj) * ff * cs(4, i, jj)
      case (y_leading$)
        b_sin = b_sin * ef(i, jj) + pd(3, jj) * ff * cs(3, i, jj)
        b_cos = b_cos * ef(i, jj) + pd(3, jj) * ff * cs(4, i, jj)
      end select
    enddo
    mode%b_sin = b_sin;  mode%b_cos = b_cos
  enddo

  ! Kicks: existing wake, then self kick, mode by mode.

  !$OMP parallel do private(jj, k, f0, i, mode, ff) if (j1 - j0 > 10000)
  do j = j0, j1
    jj = j - j0 + 1
    k = ix_z(j)
    f0 = ele%wake%sr%amp_scale * pd(4, jj) / pd(5, jj)
    if (ele%wake%sr%scale_with_length) f0 = f0 * ele%value(l$) 
    do i = 1, nm
      mode => ele%wake%sr%long(i)
      ff = f0 * mode%amp

      select case (mode%position_dependence)
      case (none$, x_leading$, y_leading$)
        pz(k) = pz(k) - w(i, jj)
      case (x_trailing$)
        pz(k) = pz(k) - w(i, jj) * x(k)
      case (y_trailing$)
        pz(k) = pz(k) - w(i, jj) * y(k)
      end select

      select case (mode%position_dependence)
      case (none$)
        pz(k) = pz(k) - ff * sin(twopi * mode%phi) / 2
      case (x_leading$, x_trailing$)
        pz(k) = pz(k) - x(k) * ff * sin(twopi * mode%phi) / 2
      case (y_leading$, y_trailing$)
        pz(k) = pz(k) - y(k) * ff * sin(twopi * mode%phi) / 2
      end select
    enddo
  enddo
  !$OMP end parallel do
enddo

end subroutine sr_longitudinal_wake_arr

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine sr_transverse_wake_arr (ele, ix_z, n_live, z, x, y, charge, p0c, px, py)
!
! Same as calling sr_transverse_wake_particle for particles ix_z(1:n_live) in order, done in the three
! steps described in sr_longitudinal_wake_arr. The recurrence only depends on z, x, y and the charge,
! and the kicks only change px and py.
!
! Input:
!   ele         -- ele_struct: Element with wakes.
!   ix_z(:)     -- integer: Particle order from order_in_z.
!   n_live      -- integer: Number of live particles.
!   z(:), x(:), y(:), charge(:), p0c(:) -- real(rp): Particle coordinates, charges and reference momenta.
!
! Output:
!   ele         -- ele_struct: Mode wake sums and %wake%sr%z_ref_trans updated.
!   px(:), py(:) -- real(rp): Kicked.
!-

subroutine sr_transverse_wake_arr (ele, ix_z, n_live, z, x, y, charge, p0c, px, py)

type (ele_struct), target :: ele
type (wake_sr_mode_struct), pointer :: mode

real(rp), pointer, intent(in) :: z(:), x(:), y(:), charge(:), p0c(:), px(:), py(:)
integer ix_z(:)

real(rp), allocatable :: ef(:,:), cs(:,:,:), pd(:,:), w(:,:,:)
real(rp) arg, f0, ff, dz, z_prev, b_sin, b_cos, a_sin, a_cos
integer n_live, i, j, jj, k, nm, j0, j1, nc

!

if (ele%wake%sr%amp_scale == 0) return
nm = size(ele%wake%sr%trans)
if (n_live == 0) return

nc = min(n_live, sr_wake_chunk)
allocate (ef(nm, nc), cs(4, nm, nc), pd(5, nc), w(2, nm, nc))

do j0 = 1, n_live, sr_wake_chunk
  j1 = min(j0 + sr_wake_chunk - 1, n_live)

  !$OMP parallel do private(jj, k, z_prev, dz, i, arg) if (j1 - j0 > 10000)
  do j = j0, j1
    jj = j - j0 + 1
    k = ix_z(j)
    if (j == 1) then
      z_prev = ele%wake%sr%z_ref_trans
    else
      z_prev = z(ix_z(j-1))
    endif
    pd(:, jj) = [z(k), x(k), y(k), abs(charge(k)), p0c(k)]
    dz = ele%wake%sr%z_scale * (z(k) - z_prev) ! Should be negative
    do i = 1, nm
      ef(i, jj) = exp(dz * ele%wake%sr%trans(i)%damp)
      arg = ele%wake%sr%z_scale * z(k) * ele%wake%sr%trans(i)%k
      cs(1, i, jj) = cos (arg)
      cs(2, i, jj) = sin (arg)
      arg = twopi * ele%wake%sr%trans(i)%phi - ele%wake%sr%z_scale * z(k) * ele%wake%sr%trans(i)%k
      cs(3, i, jj) = cos (arg)
      cs(4, i, jj) = sin (arg)
    enddo
  enddo
  !$OMP end parallel do

  ! The modes are independent: one mode at a time, its sums held in locals.

  ele%wake%sr%z_ref_trans = pd(1, j1 - j0 + 1)
  do i = 1, nm
    mode => ele%wake%sr%trans(i)
    b_sin = mode%b_sin;  b_cos = mode%b_cos;  a_sin = mode%a_sin;  a_cos = mode%a_cos
    do jj = 1, j1 - j0 + 1
      f0 = ele%wake%sr%amp_scale * pd(4, jj) / pd(5, jj)
      if (ele%wake%sr%scale_with_length) f0 = f0 * ele%value(l$) 
      ff = f0 * mode%amp
      w(1, i, jj) = b_sin * ef(i, jj) * cs(2, i, jj) + b_cos * ef(i, jj) * cs(1, i, jj)
      w(2, i, jj) = a_sin * ef(i, jj) * cs(2, i, jj) + a_cos * ef(i, jj) * cs(1, i, jj)

      if (mode%polarization /= y_polarization$) then
        if (mode%position_dependence == leading$) then
          b_sin = b_sin * ef(i, jj) + ff * cs(3, i, jj) * pd(2, jj)
          b_cos = b_cos * ef(i, jj) + ff * cs(4, i, jj) * pd(2, jj)
        else
          b_sin = b_sin * ef(i, jj) + ff * cs(3, i, jj)
          b_cos = b_cos * ef(i, jj) + ff * cs(4, i, jj)
        endif
      endif

      if (mode%polarization /= x_polarization$) then
        if (mode%position_dependence == leading$) then
          a_sin = a_sin * ef(i, jj) + ff * cs(3, i, jj) * pd(3, jj)
          a_cos = a_cos * ef(i, jj) + ff * cs(4, i, jj) * pd(3, jj)
        else
          a_sin = a_sin * ef(i, jj) + ff * cs(3, i, jj)
          a_cos = a_cos * ef(i, jj) + ff * cs(4, i, jj)
        endif
      endif
    enddo
    mode%b_sin = b_sin;  mode%b_cos = b_cos;  mode%a_sin = a_sin;  mode%a_cos = a_cos
  enddo

  !$OMP parallel do private(jj, k, i, mode) if (j1 - j0 > 10000)
  do j = j0, j1
    jj = j - j0 + 1
    k = ix_z(j)
    do i = 1, nm
      mode => ele%wake%sr%trans(i)
      if (mode%polarization /= y_polarization$) then
        if (mode%position_dependence == trailing$) then
          px(k) = px(k) - w(1, i, jj) * x(k)
        else
          px(k) = px(k) - w(1, i, jj)
        endif
      endif
      if (mode%polarization /= x_polarization$) then
        if (mode%position_dependence == trailing$) then
          py(k) = py(k) - w(2, i, jj) * y(k)
        else
          py(k) = py(k) - w(2, i, jj)
        endif
      endif
    enddo
  enddo
  !$OMP end parallel do
enddo

end subroutine sr_transverse_wake_arr

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine sr_transverse_wake_particle (ele, orbit)
!
! Subroutine to apply the short-range wake transverse component of the kick to a particle and then add 
! to the existing transverse wake the contribution from the particle.
!
! Input:
!   ele     -- Ele_struct: Element with wakes.
!   orbit   -- Coord_struct: Starting particle coords.
!
! Output:
!   ele     -- Ele_struct: Element with wakes.
!   orbit   -- Coord_struct: Ending particle coords.
!+

subroutine sr_transverse_wake_particle (ele, orbit)

type (ele_struct), target :: ele
type (wake_sr_mode_struct), pointer :: mode
type (coord_struct) orbit

integer i
real(rp) arg, f0, ff, c, s, dz, exp_factor, w_norm, w_skew

!

if (ele%wake%sr%amp_scale == 0) return
dz = ele%wake%sr%z_scale * (orbit%vec(5) - ele%wake%sr%z_ref_trans) ! Should be negative
ele%wake%sr%z_ref_trans = orbit%vec(5)

f0 = ele%wake%sr%amp_scale * abs(orbit%charge) / orbit%p0c
if (ele%wake%sr%scale_with_length) f0 = f0 * ele%value(l$) 

! Loop over all wakes

do i = 1, size(ele%wake%sr%trans)

  mode => ele%wake%sr%trans(i)
  ff = f0 * mode%amp

  ! Kick particle...

  exp_factor = exp(dz * mode%damp)

  arg = ele%wake%sr%z_scale * orbit%vec(5) * mode%k
  c = cos (arg)
  s = sin (arg)

  ! X-axis kick

  if (mode%polarization /= y_polarization$) then
    w_norm = mode%b_sin * exp_factor * s + mode%b_cos * exp_factor * c
    if (mode%position_dependence == trailing$) then
      orbit%vec(2) = orbit%vec(2) - w_norm * orbit%vec(1)
    else
      orbit%vec(2) = orbit%vec(2) - w_norm
    endif
  endif

  ! Y-axis kick

  if (mode%polarization /= x_polarization$) then
    w_skew = mode%a_sin * exp_factor * s + mode%a_cos * exp_factor * c
    if (mode%position_dependence == trailing$) then
      orbit%vec(4) = orbit%vec(4) - w_skew * orbit%vec(3)
    else
      orbit%vec(4) = orbit%vec(4) - w_skew
    endif
  endif

  ! Add to wake...

  arg = twopi * mode%phi - ele%wake%sr%z_scale * orbit%vec(5) * mode%k
  c = cos (arg)
  s = sin (arg)

  ! Add to x-axis wake (b_sin, b_cos)

  if (mode%polarization /= y_polarization$) then
    if (mode%position_dependence == leading$) then
      mode%b_sin = mode%b_sin * exp_factor + ff * c * orbit%vec(1)
      mode%b_cos = mode%b_cos * exp_factor + ff * s * orbit%vec(1)
    else
      mode%b_sin = mode%b_sin * exp_factor + ff * c
      mode%b_cos = mode%b_cos * exp_factor + ff * s
    endif
  endif

  ! Add to y-axis wake (a_sin, a_cos)

  if (mode%polarization /= x_polarization$) then
    if (mode%position_dependence == leading$) then
      mode%a_sin = mode%a_sin * exp_factor + ff * c * orbit%vec(3)
      mode%a_cos = mode%a_cos * exp_factor + ff * s * orbit%vec(3)
    else
      mode%a_sin = mode%a_sin * exp_factor + ff * c
      mode%a_cos = mode%a_cos * exp_factor + ff * s
    endif
  endif

enddo

end subroutine sr_transverse_wake_particle

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine sr_z_long_wake (ele, z, x, y, charge, p0c, state, pz, z_ave)
!
! Subroutine to apply the short-range z-wake kick to the particles.
!
! Input:
!   ele           -- ele_struct: Element with wake.
!   z(:), x(:), y(:), charge(:), p0c(:), state(:) -- Particle coordinates, charges, reference momenta and states.
!   z_ave         -- real(rp): Average z-position of all live particles.
!
! Output:
!   pz(:)         -- real(rp): Kicked.
!   state(:)      -- integer: Set lost if the bunch is too long for the wake.
!+

subroutine sr_z_long_wake (ele, z, x, y, charge, p0c, state, pz, z_ave)

use spline_mod

type (ele_struct), target :: ele
type (wake_sr_struct), pointer :: sr
type (wake_sr_z_long_struct), pointer :: srz

real(rp), pointer, intent(in) :: z(:), x(:), y(:), charge(:), p0c(:), pz(:)
integer, pointer, intent(in) :: state(:)

real(rp) f0, ff, f_add, kick, dz, rz_rel, r1, r2
real(rp) z_ave

integer i, j, ix1, ix2, n2, n_bad, nn
logical ok

character(*), parameter :: r_name = 'sr_z_long_wake'

!

sr => ele%wake%sr
if (sr%amp_scale == 0) return

srz => sr%z_long
if (srz%dz == 0) return

f0 = sr%amp_scale
if (sr%scale_with_length) f0 = f0 * ele%value(l$) 

! Compute binned bunch distribution and wake

nn = size(srz%w_out)
n2 = (nn - 1) / 2
srz%w_out = 0
n_bad = 0

do i = 1, size(z)
  if (state(i) /= alive$) cycle

  rz_rel = sr%z_scale * (z(i) - z_ave) / srz%dz + n2 + 1 
  ix1 = floor(rz_rel)
  ix2 = ix1 + 1
  if (ix1 < 1 .or. ix2 > nn) then
    n_bad = n_bad + 1
    cycle
  endif

  r1 = (ix2 - rz_rel) * charge(i)
  r2 = (rz_rel - ix1) * charge(i)

  select case (srz%position_dependence)
  case (none$, x_trailing$, y_trailing$)
    srz%w_out(ix1) = srz%w_out(ix1) + r1
    srz%w_out(ix2) = srz%w_out(ix2) + r2
  case (x_leading$)
    srz%w_out(ix1) = srz%w_out(ix1) + r1 * x(i)
    srz%w_out(ix2) = srz%w_out(ix2) + r2 * x(i)
  case (y_leading$)
    srz%w_out(ix1) = srz%w_out(ix1) + r1 * y(i)
    srz%w_out(ix2) = srz%w_out(ix2) + r2 * y(i)
  end select
enddo

if (n_bad > 0.01 * size(z)) then
  call out_io (s_error$, r_name, &
      'The bunch is longer than the sr-z wake can handle for element: ' // ele%name)
  state(size(state)) = lost$   ! As before: the particle the loop above ended on.
  return
endif

call fft_1d(srz%w_out, -1)
srz%w_out = srz%w_out * srz%fw * f0 / nn
call fft_1d(srz%w_out, 1)

! Apply wake
! Notice that charge(i) does not appear here.

do i = 1, size(z)
  if (state(i) /= alive$) cycle

  rz_rel = sr%z_scale * (z(i) - z_ave) / srz%dz + n2 + 1
  ix1 = MOD(floor(rz_rel) + n2 - 1, nn) + 1
  ix2 = MOD(ix1, nn) + 1

  r2 = MOD(rz_rel, 1.0_rp)
  r1 = 1 - r2

  kick = (r1 * srz%w_out(ix1) + r2 * srz%w_out(ix2)) / p0c(i)

  select case (srz%position_dependence)
  case (none$, x_leading$, y_leading$)
    pz(i) = pz(i) - kick
  case (x_trailing$)
    pz(i) = pz(i) - kick * x(i)
  case (y_trailing$)
    pz(i) = pz(i) - kick * y(i)
  end select
enddo

end subroutine sr_z_long_wake

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine order_particles_in_z (bunch)
!
! Routine to order the particles longitudinally in terms of decreasing %vec(5).
! That is from large z (head of bunch) to small z.
! Only live particles are ordered.
! The relative order of particles with equal %vec(5) is arbitrary and may change from call to call.
!
! Input:
!   bunch     -- Bunch_struct: collection of particles.
!     %particle(j)%vec(5) -- Longitudinal position of j^th particle.
!
! Output:
!   bunch     -- bunch_struct: collection of particles.
!     %ix_z(:)   -- Index for the ordering. 
!                   Order is from large z (head of bunch) to small z.
!                   That is: %bunch%ix_z(1) is the particle at the bunch head.
!                   Only live particles are ordered so if particle with index %bunch%ix_z(i)
!                     is dead, all particles with index %bunch%ix_z(j) with j > i are dead.
!-

Subroutine order_particles_in_z (bunch)

implicit none

type (bunch_struct), target :: bunch
real(rp), pointer :: z(:)
integer, pointer :: state(:)

! bunch%ix_z can be stale if the particle array has been reallocated (for example, by
! remove_dead_from_bunch) without ix_z being resized to match. re_allocate is a no-op
! when ix_z is already the right size.

call re_allocate(bunch%ix_z, size(bunch%particle))
z => bunch%particle%vec(5);  state => bunch%particle%state
call order_in_z (z, state, bunch%ix_z, bunch%n_live)

end subroutine order_particles_in_z

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine order_in_z (z, state, ix_z, n_live)
!
! order_particles_in_z for particles given by their z and state arrays.
!
! Input:
!   z(:)      -- real(rp): Particle z.
!   state(:)  -- integer: Particle states.
!   ix_z(:)   -- integer: If a permutation of 1..size(z) (as left by a previous call), the keys are sorted
!                  starting from this order, which is faster when the particles have kept their order.
!                  The result is the same up to the order of equal z.
!
! Output:
!   ix_z(:)   -- integer: Order from large z to small z, live particles first. Same size as z.
!   n_live    -- integer: Number of live particles.
!-

subroutine order_in_z (z, state, ix_z, n_live)

implicit none

real(rp), pointer, intent(in) :: z(:)
real(rp), allocatable :: z_key(:), key2(:)
integer, pointer, intent(in) :: state(:)
integer ix_z(:)
integer, allocatable :: perm(:), ix_new(:)
integer n_live, ix, nm, n_max
logical(1), allocatable :: seen(:)
logical warm

!

n_max = size(z)

! Sort all particles from large z (head of bunch) to small z.
! A full n*log(n) sort is used rather than an incremental sort. The incremental sort is order n
! when the particles are already nearly ordered but degrades to order n^2 when the particles are far
! from ordered (which happens, for example, after tracking a bunch through a bend with dispersion),
! and it churns heap allocations on every move. The full sort avoids both problems.
!
! The sort keys are gathered into a contiguous array since sorting on the strided z(:)
! section (bunch%particle%vec(5)) directly would touch one cache line per comparison. The key is -vec(5) so that an
! ascending sort gives the head-to-tail order directly. Dead particles are given a key of huge()
! so they sort to the end without their coordinates (which may not even be finite) entering the
! comparisons of the live particles.

allocate (z_key(n_max))

nm = 0
!$OMP parallel do reduction(+:nm) if (n_max > 10000)
do ix = 1, n_max
  if (state(ix) == alive$) then
    nm = nm + 1
    z_key(ix) = -z(ix)
  else
    z_key(ix) = huge(0.0_rp)
  endif
enddo
!$OMP end parallel do

! Warm start from the previous order if ix_z is a permutation (n values in range, every index seen).

warm = (size(ix_z) == n_max .and. n_max > 1)
if (warm) warm = (minval(ix_z) >= 1 .and. maxval(ix_z) <= n_max)
if (warm) then
  allocate (seen(n_max))
  seen = .false.
  !$OMP parallel do if (n_max > 10000)
  do ix = 1, n_max
    seen(ix_z(ix)) = .true.
  enddo
  !$OMP end parallel do
  warm = all(seen)
endif

if (warm) then
  allocate (key2(n_max), perm(n_max), ix_new(n_max))
  !$OMP parallel do if (n_max > 10000)
  do ix = 1, n_max
    key2(ix) = z_key(ix_z(ix))
  enddo
  !$OMP end parallel do
  call index_sort_blocked (key2, perm)
  !$OMP parallel do if (n_max > 10000)
  do ix = 1, n_max
    ix_new(ix) = ix_z(perm(ix))
  enddo
  !$OMP end parallel do
  ix_z = ix_new
else
  call index_sort_blocked (z_key, ix_z)
endif
n_live = nm

end subroutine order_in_z

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine index_sort_blocked (key, ix)
!
! Routine to compute ix such that key(ix(:)) is in ascending order, like indexer, using OpenMP for
! large arrays: blocks of a fixed size are sorted in parallel with indexer and then merged pairwise.
! Each merge round is split into pieces of a fixed size, the start of each piece in the two runs found by
! binary search, so that all threads take part in the last rounds too. The pieces give the same result as
! merging each pair of runs in one go. The block size does not depend on the number of threads, so neither
! does the result. The order of equal keys may differ from indexer's.
!
! Input:
!   key(:)    -- real(rp): Sort keys.
!
! Output:
!   ix(:)     -- integer: Index array. Same size as key.
!-

subroutine index_sort_blocked (key, ix)

implicit none

real(rp) key(:)
integer ix(:)
integer, allocatable :: tmp(:)
integer, parameter :: blk = 16384
integer n, nb, ib, i0, i1, width, s, m, e, ip
logical has_nan

!

n = size(key)
if (n <= blk) then
  call indexer (key, ix)
  return
endif

nb = (n + blk - 1) / blk
has_nan = .false.
!$OMP parallel do private(i0, i1) reduction(.or.:has_nan)
do ib = 1, nb
  i0 = (ib - 1) * blk + 1
  i1 = min(ib * blk, n)
  call indexer (key(i0:i1), ix(i0:i1))
  ix(i0:i1) = ix(i0:i1) + (i0 - 1)
  if (any(key(i0:i1) /= key(i0:i1))) has_nan = .true.
enddo
!$OMP end parallel do

allocate (tmp(n))
width = blk
do while (width < n)
  if (has_nan) then
    ! With NaN keys the binary search for the piece boundaries is not valid.
    !$OMP parallel do private(s, m, e)
    do ib = 1, (n + 2*width - 1) / (2*width)
      s = (ib - 1) * 2 * width + 1
      m = min(s + width - 1, n)
      e = min(s + 2 * width - 1, n)
      call merge_runs (s, m, e)
      ix(s:e) = tmp(s:e)
    enddo
    !$OMP end parallel do
  else
    ! Pieces of blk outputs. Since 2*width is a multiple of blk, each piece is within one pair of runs.
    !$OMP parallel do private(i0, i1, s, m, e)
    do ip = 1, nb
      i0 = (ip - 1) * blk + 1
      i1 = min(ip * blk, n)
      s = ((i0 - 1) / (2 * width)) * 2 * width + 1
      m = min(s + width - 1, n)
      e = min(s + 2 * width - 1, n)
      call merge_piece (s, m, e, i0, i1)
    enddo
    !$OMP end parallel do
    !$OMP parallel do private(i0, i1)
    do ip = 1, nb
      i0 = (ip - 1) * blk + 1
      i1 = min(ip * blk, n)
      ix(i0:i1) = tmp(i0:i1)
    enddo
    !$OMP end parallel do
  endif
  width = 2 * width
enddo

!----------------------
contains

! Merge the sorted runs ix(s:m) and ix(m+1:e) into tmp(s:e). Ties take the left run first.

subroutine merge_runs (s, m, e)
integer s, m, e, i, j, k
i = s;  j = m + 1
do k = s, e
  if (j > e) then
    tmp(k) = ix(i);  i = i + 1
  elseif (i > m) then
    tmp(k) = ix(j);  j = j + 1
  elseif (key(ix(j)) < key(ix(i))) then
    tmp(k) = ix(j);  j = j + 1
  else
    tmp(k) = ix(i);  i = i + 1
  endif
enddo
end subroutine merge_runs

! Outputs k0 through k1 of merge_runs (s, m, e), into tmp(k0:k1). The numbers of elements of each run that
! merge_runs outputs before position k0 are found by binary search.

subroutine merge_piece (s, m, e, k0, k1)
integer s, m, e, k0, k1, la, lb, i, j, k, lo, hi

la = m - s + 1;  lb = e - m
k = k0 - s
lo = max(0, k - lb);  hi = min(k, la)
do while (lo < hi)
  i = (lo + hi) / 2;  j = k - i
  ! merge_runs outputs the (i+1)th of the left run before the jth of the right run.
  if (key(ix(m+j)) < key(ix(s+i))) then
    hi = i
  else
    lo = i + 1
  endif
enddo

i = s + lo;  j = m + 1 + k - lo
do k = k0, k1
  if (j > e) then
    tmp(k) = ix(i);  i = i + 1
  elseif (i > m) then
    tmp(k) = ix(j);  j = j + 1
  elseif (key(ix(j)) < key(ix(i))) then
    tmp(k) = ix(j);  j = j + 1
  else
    tmp(k) = ix(i);  i = i + 1
  endif
enddo
end subroutine merge_piece

end subroutine index_sort_blocked

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine track1_sr_wake (bunch, ele)
!
! Subroutine to apply the short range wake fields to a bunch. 
!
! Note: If ele has short range mode wakes, bunch%ix_z must first be set by calling order_particles_in_z.
! The z_long wake does not use bunch%ix_z.
!
! Input:
!   bunch         -- bunch_struct: Bunch of particles.
!   ele           -- ele_struct: Element with wakefields.
!
! Output:
!   bunch         -- bunch_struct: Bunch with wakefields applied to the particles.
!-

subroutine track1_sr_wake (bunch, ele)

implicit none

type (bunch_struct), target :: bunch
type (ele_struct) ele
real(rp), pointer :: x(:), px(:), y(:), py(:), z(:), pz(:), charge(:), p0c(:)
integer, pointer :: state(:)

!

x => bunch%particle%vec(1);  px => bunch%particle%vec(2)
y => bunch%particle%vec(3);  py => bunch%particle%vec(4)
z => bunch%particle%vec(5);  pz => bunch%particle%vec(6)
charge => bunch%particle%charge;  p0c => bunch%particle%p0c;  state => bunch%particle%state
call track1_sr_wake_arr (ele, bunch%ix_z, bunch%n_live, x, px, y, py, z, pz, charge, p0c, state)

end subroutine track1_sr_wake

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine track1_sr_wake_arr (ele, ix_z, n_live, x, px, y, py, z, pz, charge, p0c, state)
!
! track1_sr_wake for particles given by their coordinate arrays.
!
! Input:
!   ele         -- ele_struct: Element with wakefields.
!   ix_z(:)     -- integer: Particle order from order_in_z. Only used, with n_live, by the mode wakes
!                    (it need not be set for an element with only a z_long wake).
!   n_live      -- integer: Number of live particles (from order_in_z).
!   x(:), ..., pz(:), charge(:), p0c(:), state(:) -- Particle coordinates, charges, reference momenta and states.
!
! Output:
!   px(:), py(:), pz(:) -- real(rp): Kicked.
!   state(:)    -- integer: All set lost if the bunch is too long for the wake.
!-

subroutine track1_sr_wake_arr (ele, ix_z, n_live, x, px, y, py, z, pz, charge, p0c, state)

implicit none

type (ele_struct) ele

real(rp), pointer, intent(in) :: x(:), px(:), y(:), py(:), z(:), pz(:), charge(:), p0c(:)
integer, pointer, intent(in) :: state(:)
integer ix_z(:)
integer i1, i2, n_live, n_alive

character(*), parameter :: r_name = 'track1_sr_wake'

!-----------------------------------

if (.not. bmad_com%sr_wakes_on) return
if (.not. associated(ele%wake)) return

n_alive = count(state == alive$)
if (n_alive == 0) return    ! No one left alive.

! Head (i1) and tail (i2) particles.
! These are found directly since ix_z is only set if the mode wakes need it.

i1 = maxloc(z, 1, mask = (state == alive$))
i2 = minloc(z, 1, mask = (state == alive$))

! Error check and zero wake sums

if (ele%wake%sr%z_max > 0 .and. z(i1) - z(i2) > ele%wake%sr%z_max) then
  call out_io (s_error$, r_name, &
      'The bunch is longer than the sr wake can handle for element: ' // ele%name)
  state = lost$
  return
endif

! Mode wakes

ele%wake%sr%long%b_sin = 0
ele%wake%sr%long%b_cos = 0
ele%wake%sr%long%a_sin = 0
ele%wake%sr%long%a_cos = 0
ele%wake%sr%z_ref_long = z(i1)

ele%wake%sr%trans%b_sin = 0
ele%wake%sr%trans%b_cos = 0
ele%wake%sr%trans%a_sin = 0
ele%wake%sr%trans%a_cos = 0
ele%wake%sr%z_ref_trans = z(i1)

! Z-wake

call sr_z_long_wake(ele, z, x, y, charge, p0c, state, pz, z((i1+i2)/2))

! Loop over all particles in the bunch and apply the mode wakes.
! The longitudinal and transverse mode wakes are independent of each other (separate wake sums,
! and the kicks change different coordinates), so they are done in separate loops.

if (size(ele%wake%sr%long) == 0 .and. size(ele%wake%sr%trans) == 0) return

call sr_longitudinal_wake_arr (ele, ix_z, n_live, z, x, y, charge, p0c, pz)
call sr_transverse_wake_arr (ele, ix_z, n_live, z, x, y, charge, p0c, px, py)

end subroutine track1_sr_wake_arr

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Function sr_wake_null (ele) result (is_null)
!
! True if track1_sr_wake would not kick any particle: sr wakes off, no wake, zero amplitude scale, or a
! zero length element whose wakes scale with length (the mode and z wake kicks are then all exactly zero).
! Its bunch length check (sr_wake_length_check) still applies. An element with a z wake table is never
! null here (its range check can mark a particle lost).
!
! Input:
!   ele       -- ele_struct: Element with the wake (pointer_to_wake_ele).
!
! Output:
!   is_null   -- logical: True if the sort and the mode sums can be skipped.
!-

function sr_wake_null (ele) result (is_null)

type (ele_struct) ele
logical is_null

is_null = .true.
if (.not. bmad_com%sr_wakes_on) return
if (.not. associated(ele%wake)) return
is_null = (ele%wake%sr%z_long%dz == 0 .and. (ele%wake%sr%amp_scale == 0 .or. &
                                  (ele%wake%sr%scale_with_length .and. ele%value(l$) == 0)))

end function sr_wake_null

!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!--------------------------------------------------------------------------
!+
! Subroutine sr_wake_length_check (ele, z, state)
!
! The bunch length check of track1_sr_wake_arr (all particles lost if the live particles span more than
! the wake's z_max), for a wake that sr_wake_null says gives no kicks. Needs no z ordering.
!
! Input:
!   ele       -- ele_struct: Element with the wake.
!   z(:)      -- real(rp): Particle z.
!   state(:)  -- integer: Particle states.
!
! Output:
!   state(:)  -- integer: All lost if the bunch is too long.
!-

subroutine sr_wake_length_check (ele, z, state)

type (ele_struct) ele
real(rp), pointer, intent(in) :: z(:)
integer, pointer, intent(in) :: state(:)
real(rp) z_lo, z_hi
integer i, n
character(*), parameter :: r_name = 'track1_sr_wake'

if (.not. bmad_com%sr_wakes_on) return
if (.not. associated(ele%wake)) return
if (ele%wake%sr%z_max <= 0) return

n = 0;  z_lo = huge(1.0_rp);  z_hi = -huge(1.0_rp)
!$OMP parallel do reduction(+:n) reduction(min:z_lo) reduction(max:z_hi) if (size(z) > 10000)
do i = 1, size(z)
  if (state(i) /= alive$) cycle
  n = n + 1
  z_lo = min(z_lo, z(i));  z_hi = max(z_hi, z(i))
enddo
!$OMP end parallel do
if (n == 0) return

if (z_hi - z_lo > ele%wake%sr%z_max) then
  call out_io (s_error$, r_name, &
      'The bunch is longer than the sr wake can handle for element: ' // ele%name)
  state = lost$
endif

end subroutine sr_wake_length_check

end module
