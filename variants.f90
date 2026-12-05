! ifx -O2 -fiopenmp -fopenmp-targets=spir64 variants.f90
! Fortran spellings next to atomic_capture.cpp: run ./compare.sh to see the SPIR-V atomic per kernel.
subroutine scatter_f_old(n, nbins, bin, counter, pos)
    integer, intent(in) :: n, nbins, bin(n)
    integer, intent(inout) :: counter(nbins), pos(n)
    integer :: i, p
    !$omp target teams distribute parallel do private(p) map(to: bin) map(tofrom: counter, pos)
    do i = 1, n
        !$omp atomic capture
        p = counter(bin(i))
        counter(bin(i)) = counter(bin(i)) + 1
        !$omp end atomic
        pos(i) = p + 1
    end do
end subroutine

subroutine scatter_f_new(n, nbins, bin, counter, pos)
    integer, intent(in) :: n, nbins, bin(n)
    integer, intent(inout) :: counter(nbins), pos(n)
    integer :: i, p
    !$omp target teams distribute parallel do private(p) map(to: bin) map(tofrom: counter, pos)
    do i = 1, n
        !$omp atomic capture
        counter(bin(i)) = counter(bin(i)) + 1
        p = counter(bin(i))
        !$omp end atomic
        pos(i) = p
    end do
end subroutine

subroutine scatter_f_new_rev(n, nbins, bin, counter, pos)
    integer, intent(in) :: n, nbins, bin(n)
    integer, intent(inout) :: counter(nbins), pos(n)
    integer :: i, p
    !$omp target teams distribute parallel do private(p) map(to: bin) map(tofrom: counter, pos)
    do i = 1, n
        !$omp atomic capture
        counter(bin(i)) = 1 + counter(bin(i))
        p = counter(bin(i))
        !$omp end atomic
        pos(i) = p
    end do
end subroutine

subroutine scatter_f_update(n, nbins, bin, counter, pos)
    integer, intent(in) :: n, nbins, bin(n)
    integer, intent(inout) :: counter(nbins), pos(n)
    integer :: i
    !$omp target teams distribute parallel do map(to: bin) map(tofrom: counter, pos)
    do i = 1, n
        !$omp atomic update
        counter(bin(i)) = counter(bin(i)) + 1
        pos(i) = 0
    end do
end subroutine

program main
end program main
